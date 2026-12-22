import Foundation

/// An address to connect to that did not come from the library: something the
/// user typed into Quick Connect, or a `vnc://` or `rdp://` link they opened.
public struct ConnectionTarget: Hashable, Sendable {
    public var host: String
    public var port: Int
    public var username: String?
    public var password: String?
    public var name: String?
    public var kind: ComputerKind
    public var remoteProtocol: ScreenSharingProtocol
    /// Route the connection through an SSH tunnel.
    public var usesSSH: Bool
    public var observeOnly: Bool
    /// Where the address was found, kept if the connection is saved.
    public var origin: ComputerOrigin

    public init(
        host: String,
        port: Int = Computer.defaultPort,
        username: String? = nil,
        password: String? = nil,
        name: String? = nil,
        kind: ComputerKind = .mac,
        remoteProtocol: ScreenSharingProtocol = .vnc,
        usesSSH: Bool = false,
        observeOnly: Bool = false,
        origin: ComputerOrigin = .manual
    ) {
        self.host = host
        self.port = port
        self.username = username
        self.password = password
        self.name = name
        self.kind = kind
        self.remoteProtocol = remoteProtocol
        self.usesSSH = usesSSH
        self.observeOnly = observeOnly
        self.origin = origin
    }

    /// The host and the port, the way the two are written together.
    public var address: String {
        host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)"
    }

    /// Schemes OpenScreens registers for.
    public static let urlSchemes: Set<String> = ["vnc", "openscreens", "openscreens-ssh"]

    /// Schemes an address can be typed or pasted with.
    static let typedSchemes: Set<String> = urlSchemes.union(["rdp"])

    // MARK: - Parsing

    /// Parses what a person might type into an address field.
    ///
    /// Accepts bare hosts and addresses, `host:port`, `user@host`, bracketed
    /// and bare IPv6, VNC display numbers (`host:1` means port 5901), and full
    /// `vnc://` and `rdp://` URLs. Port 3389 is Remote Desktop's, and an
    /// address with it is taken to be one.
    public init?(text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(" ") else { return nil }

        if let schemeEnd = trimmed.range(of: "://") {
            let scheme = trimmed[..<schemeEnd.lowerBound].lowercased()
            guard let url = URL(string: trimmed) else { return nil }
            self.init(url: url, schemes: ConnectionTarget.typedSchemes)
            return
        }

        var remainder = Substring(trimmed)
        var username: String?
        var password: String?
        if let at = remainder.lastIndex(of: "@") {
            let credentials = remainder[..<at]
            remainder = remainder[remainder.index(after: at)...]
            if let colon = credentials.firstIndex(of: ":") {
                username = String(credentials[..<colon])
                password = String(credentials[credentials.index(after: colon)...])
            } else {
                username = String(credentials)
            }
        }

        guard let (host, port) = ConnectionTarget.splitHostAndPort(remainder) else { return nil }
        let remoteProtocol: ScreenSharingProtocol = port == ScreenSharingProtocol.rdp.defaultPort ? .rdp : .vnc
        self.init(
            host: host,
            port: port ?? Computer.defaultPort,
            username: username.flatMap { $0.isEmpty ? nil : $0 },
            password: password.flatMap { $0.isEmpty ? nil : $0 },
            kind: remoteProtocol == .rdp ? .windows : .mac,
            remoteProtocol: remoteProtocol)
    }

    /// Parses a connection link.
    ///
    /// `vnc://[user[:password]@]host[:port]` is the conventional form.
    /// `openscreens://` accepts the same and adds query options: `name`,
    /// `kind`, `protocol=rdp`, `ssh=1`, `observe=1`. Only the schemes the app
    /// registers are links; `rdp://` is an address that can be typed.
    public init?(url: URL) {
        self.init(url: url, schemes: ConnectionTarget.urlSchemes)
    }

    private init?(url: URL, schemes: Set<String>) {
        guard let scheme = url.scheme?.lowercased(),
              schemes.contains(scheme),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let rawHost = components.host, !rawHost.isEmpty else { return nil }

        // URLComponents keeps IPv6 brackets and percent-encodes zone IDs.
        var host = rawHost
        let isBracketed = host.hasPrefix("[") && host.hasSuffix("]")
        if isBracketed {
            host = String(host.dropFirst().dropLast())
        }
        host = host.removingPercentEncoding ?? host
        guard isBracketed || host.contains(":")
            ? ConnectionTarget.isIPv6Address(host)
            : ConnectionTarget.isPlausibleHost(host) else { return nil }
        if let port = components.port, !ConnectionTarget.isValidPort(port) {
            return nil
        }

        let query = Dictionary(
            (components.queryItems ?? []).map { ($0.name.lowercased(), $0.value ?? "") },
            uniquingKeysWith: { first, _ in first })
        func flag(_ name: String) -> Bool {
            guard let value = query[name]?.lowercased() else { return false }
            return value.isEmpty || value == "1" || value == "true" || value == "yes"
        }

        let remoteProtocol: ScreenSharingProtocol = scheme == "rdp"
            ? .rdp
            : query["protocol"].flatMap { ScreenSharingProtocol(rawValue: $0.lowercased()) } ?? .vnc
        let port = remoteProtocol == .rdp
            ? components.port ?? ScreenSharingProtocol.rdp.defaultPort
            : components.port.map(ConnectionTarget.normalizedPort) ?? Computer.defaultPort
        self.init(
            host: host,
            port: port,
            username: components.user.flatMap { $0.isEmpty ? nil : $0 },
            password: components.password.flatMap { $0.isEmpty ? nil : $0 },
            name: query["name"].flatMap { $0.isEmpty ? nil : $0 },
            kind: query["kind"].flatMap(ComputerKind.init(rawValue:)) ?? (remoteProtocol == .rdp ? .windows : .mac),
            remoteProtocol: remoteProtocol,
            usesSSH: scheme == "openscreens-ssh" || flag("ssh"),
            observeOnly: flag("observe"))
    }

    /// A shareable link for a computer. Never includes a password.
    public static func url(for computer: Computer) -> URL? {
        var components = URLComponents()
        components.scheme = computer.remoteProtocol == .rdp ? "rdp" : "vnc"
        components.host = computer.host.contains(":") ? "[\(computer.host)]" : computer.host
        if let username = computer.username, !username.isEmpty {
            components.percentEncodedUser = escapedUserName(username)
        }
        if computer.port != computer.remoteProtocol.defaultPort {
            components.port = computer.port
        }
        return components.url
    }

    /// A user name as a link carries it: everything but letters, digits and
    /// `-._~` escaped.
    ///
    /// It is escaped here and not left to the system, which has changed its
    /// mind about a colon. The Foundation of macOS 27 escapes one in a user
    /// name and the one before it leaves it alone, and a link with a colon
    /// there reads back as a user name and a password.
    static func escapedUserName(_ name: String) -> String {
        let plain = CharacterSet(charactersIn:
            "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return name.addingPercentEncoding(withAllowedCharacters: plain) ?? name
    }

    // MARK: - Helpers

    /// Whether an address as typed says which protocol it means, by a
    /// scheme or a port.
    public static func namesProtocol(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.contains("://") { return true }
        let host = trimmed.split(separator: "@").last.map(Substring.init) ?? Substring(trimmed)
        return splitHostAndPort(host)?.port != nil
    }

    /// VNC convention: small numbers are display numbers, offset from 5900.
    static func normalizedPort(_ value: Int) -> Int {
        (0..<100).contains(value) ? Computer.defaultPort + value : value
    }

    static func splitHostAndPort(_ text: Substring) -> (host: String, port: Int?)? {
        guard !text.isEmpty else { return nil }

        // [v6]:port
        if text.hasPrefix("[") {
            guard let close = text.firstIndex(of: "]") else { return nil }
            let host = String(text[text.index(after: text.startIndex)..<close])
            let rest = text[text.index(after: close)...]
            guard isIPv6Address(host) else { return nil }
            if rest.isEmpty { return (host, nil) }
            guard rest.hasPrefix(":"), let port = Int(rest.dropFirst()), isValidPort(port) else {
                return nil
            }
            return (host, normalizedPort(port))
        }

        let colons = text.filter { $0 == ":" }.count
        // Several colons can only be a bare IPv6 address, which cannot
        // carry a port.
        if colons > 1 {
            return isIPv6Address(String(text)) ? (String(text), nil) : nil
        }
        if colons == 1, let colon = text.firstIndex(of: ":") {
            let host = String(text[..<colon])
            let portText = text[text.index(after: colon)...]
            guard !host.isEmpty, let port = Int(portText), isValidPort(port),
                  isPlausibleHost(host) else { return nil }
            return (host, normalizedPort(port))
        }
        return isPlausibleHost(String(text)) ? (String(text), nil) : nil
    }

    private static func isValidPort(_ port: Int) -> Bool {
        (0...65535).contains(port)
    }

    /// A host name or IPv4 address, going by the characters it is made of.
    private static func isPlausibleHost(_ host: String) -> Bool {
        guard !host.isEmpty, host.count <= 255 else { return false }
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._")
        return host.unicodeScalars.allSatisfy(allowed.contains)
    }

    /// An IPv6 address, with or without a `%zone` naming the interface.
    private static func isIPv6Address(_ text: String) -> Bool {
        let parts = text.split(separator: "%", maxSplits: 1, omittingEmptySubsequences: false)
        if parts.count == 2 {
            var allowed = CharacterSet.alphanumerics
            allowed.insert(charactersIn: "-._")
            guard !parts[1].isEmpty, parts[1].unicodeScalars.allSatisfy(allowed.contains) else {
                return false
            }
        }
        var address = in6_addr()
        return inet_pton(AF_INET6, String(parts[0]), &address) == 1
    }
}
