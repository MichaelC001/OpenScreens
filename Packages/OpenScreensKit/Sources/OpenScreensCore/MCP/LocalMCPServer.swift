import Foundation
import Network
import Observation

/// A local-only Model Context Protocol server over HTTP on `127.0.0.1`.
///
/// Off by default. Rejects non-loopback `Host` and `Origin` headers to guard
/// against DNS rebinding and cross-origin browser requests.
@MainActor
@Observable
public final class LocalMCPServer {

    public enum Status: Equatable, Sendable {
        case stopped
        case starting
        case listening(port: UInt16)
        case failed(String)
    }

    public private(set) var status: Status = .stopped

    public var listeningPort: UInt16? {
        if case .listening(let port) = status { return port }
        return nil
    }

    public var endpointURL: URL? {
        listeningPort.flatMap { URL(string: "http://127.0.0.1:\($0)/mcp") }
    }

    @ObservationIgnored private let handler: LibraryMCPHandler
    @ObservationIgnored private let queue = DispatchQueue(label: "com.burakgon.openscreens.mcp")
    @ObservationIgnored private var listener: NWListener?
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private nonisolated let connections: OpenConnections

    /// - Parameters:
    ///   - patience: How long a request may take to come. It comes from this
    ///     Mac, where nothing takes long.
    ///   - maximumConnections: How many are waited for at once. A client
    ///     makes one at a time.
    public init(
        handler: LibraryMCPHandler,
        patience: TimeInterval = 10,
        maximumConnections: Int = 32
    ) {
        self.handler = handler
        connections = OpenConnections(patience: patience, maximum: maximumConnections)
    }

    /// Starts listening on `127.0.0.1` at `port` (pass `0` for any free port).
    public func start(port: UInt16) {
        stop()
        generation &+= 1
        let activeGeneration = generation
        status = .starting

        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        let endpointPort: NWEndpoint.Port = port == 0
            ? .any
            : (NWEndpoint.Port(rawValue: port) ?? .any)
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: endpointPort)

        let newListener: NWListener
        do {
            newListener = try NWListener(using: parameters)
        } catch {
            status = .failed(error.localizedDescription)
            return
        }

        newListener.stateUpdateHandler = { [weak self, weak newListener] state in
            let boundPort = newListener?.port?.rawValue
            Task { @MainActor [weak self] in
                guard let self, self.generation == activeGeneration else { return }
                switch state {
                case .ready:
                    if let boundPort {
                        self.status = .listening(port: boundPort)
                    } else {
                        self.status = .failed("Could not determine the listening port.")
                    }
                case .failed(let error):
                    self.status = .failed(error.localizedDescription)
                    self.listener?.cancel()
                    self.listener = nil
                case .cancelled:
                    if case .failed = self.status { break }
                    self.status = .stopped
                default:
                    break
                }
            }
        }

        newListener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection, generation: activeGeneration)
        }

        listener = newListener
        newListener.start(queue: queue)
    }

    public func stop() {
        generation &+= 1
        let active = listener
        listener = nil
        active?.cancel()
        status = .stopped
    }

    /// JSON snippet clients can paste into their MCP configuration.
    public static func clientConfigurationJSON(port: Int) -> String {
        """
        {
          "mcpServers": {
            "openscreens": {
              "url": "http://127.0.0.1:\(port)/mcp"
            }
          }
        }
        """
    }

    // MARK: - HTTP connection handling

    private nonisolated func accept(_ connection: NWConnection, generation: UInt64) {
        guard connections.count < connections.maximum else {
            connection.cancel()
            return
        }
        connections.count += 1
        let session = HTTPConnection(
            connection: connection, queue: queue, patience: connections.patience
        ) { [weak self] request in
            await self?.respond(to: request, generation: generation)
                ?? HTTPResponse(status: 503, reason: "Service Unavailable")
        } ended: { [connections] in
            connections.count -= 1
        }
        session.start()
    }

    private func respond(to request: HTTPRequest, generation: UInt64) -> HTTPResponse {
        guard self.generation == generation else {
            return HTTPResponse(status: 503, reason: "Service Unavailable")
        }
        guard Self.isAllowedLoopbackHost(request.headers["host"]) else {
            return HTTPResponse(status: 403, reason: "Forbidden", body: Data("Forbidden host".utf8))
        }
        if let origin = request.headers["origin"], !Self.isAllowedLoopbackOrigin(origin) {
            return HTTPResponse(status: 403, reason: "Forbidden", body: Data("Forbidden origin".utf8))
        }

        let path = request.path.split(separator: "?", maxSplits: 1).first.map(String.init) ?? request.path
        guard path == "/mcp" || path == "/" else {
            return HTTPResponse(status: 404, reason: "Not Found", body: Data("Not Found".utf8))
        }

        switch request.method {
        case "POST":
            if let reply = handler.handleMessage(request.body) {
                return HTTPResponse(
                    status: 200,
                    reason: "OK",
                    contentType: "application/json",
                    body: reply)
            }
            return HTTPResponse(status: 202, reason: "Accepted")

        case "DELETE":
            return HTTPResponse(status: 200, reason: "OK")

        default:
            return HTTPResponse(
                status: 405,
                reason: "Method Not Allowed",
                extraHeaders: [("Allow", "POST, DELETE")])
        }
    }

    /// Accepts only `127.0.0.1`, `localhost`, or `[::1]` (with optional port).
    static func isAllowedLoopbackHost(_ header: String?) -> Bool {
        guard let raw = header?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !raw.isEmpty else { return false }
        let host: String
        if raw.hasPrefix("[") {
            guard let end = raw.firstIndex(of: "]") else { return false }
            host = String(raw[raw.index(after: raw.startIndex)..<end])
            let rest = raw[raw.index(after: end)...]
            if !rest.isEmpty && !rest.hasPrefix(":") { return false }
        } else {
            host = raw.split(separator: ":", maxSplits: 1).first.map(String.init) ?? raw
        }
        return host == "127.0.0.1" || host == "localhost" || host == "::1"
    }

    static func isAllowedLoopbackOrigin(_ origin: String) -> Bool {
        guard let url = URL(string: origin),
              let host = url.host?.lowercased() else { return false }
        return host == "127.0.0.1" || host == "localhost" || host == "::1"
    }
}

// MARK: - Minimal single-request HTTP/1.1 reader/writer

private struct HTTPRequest: Sendable {
    var method: String
    var path: String
    var headers: [String: String]
    var body: Data
}

private struct HTTPResponse: Sendable {
    var status: Int
    var reason: String
    var contentType: String = "text/plain; charset=utf-8"
    var extraHeaders: [(String, String)] = []
    var body: Data = Data()

    func serialized() -> Data {
        var lines = [
            "HTTP/1.1 \(status) \(reason)",
            "Content-Type: \(contentType)",
            "Content-Length: \(body.count)",
            "Cache-Control: no-store",
            "Connection: close",
        ]
        for (name, value) in extraHeaders {
            lines.append("\(name): \(value)")
        }
        var data = Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
        data.append(body)
        return data
    }
}

/// The connections that are open. Used on the server's queue only.
private final class OpenConnections: @unchecked Sendable {
    let patience: TimeInterval
    let maximum: Int
    var count = 0

    init(patience: TimeInterval, maximum: Int) {
        self.patience = patience
        self.maximum = maximum
    }
}

private final class HTTPConnection: @unchecked Sendable {
    private static let maxHeaderBytes = 16 * 1024
    private static let maxTotalBytes = 256 * 1024
    private static let headerSeparator = Data("\r\n\r\n".utf8)

    private let connection: NWConnection
    private let queue: DispatchQueue
    private let patience: TimeInterval
    private let respond: @Sendable (HTTPRequest) async -> HTTPResponse
    /// Called once, on the queue, when the connection has been closed.
    private var ended: (@Sendable () -> Void)?
    private var buffer = Data()
    private var finished = false
    /// Keeps this connection alive until the response is sent or it closes.
    private var retainSelf: HTTPConnection?

    init(
        connection: NWConnection,
        queue: DispatchQueue,
        patience: TimeInterval,
        respond: @escaping @Sendable (HTTPRequest) async -> HTTPResponse,
        ended: @escaping @Sendable () -> Void
    ) {
        self.connection = connection
        self.queue = queue
        self.patience = patience
        self.respond = respond
        self.ended = ended
    }

    func start() {
        retainSelf = self
        connection.stateUpdateHandler = { [weak self] state in
            if case .failed = state { self?.close() }
            if case .cancelled = state { self?.close() }
        }
        connection.start(queue: queue)
        receiveMore()
        queue.asyncAfter(deadline: .now() + patience) { [weak self] in
            guard let self, !self.finished else { return }
            self.close()
        }
    }

    private func receiveMore() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self, !self.finished else { return }
            if let data, !data.isEmpty {
                self.buffer.append(data)
            }
            if self.buffer.count > Self.maxTotalBytes {
                self.sendAndClose(HTTPResponse(status: 413, reason: "Payload Too Large"))
                return
            }
            switch self.parseBuffer() {
            case .complete(let request):
                self.finished = true
                let respond = self.respond
                Task { [weak self] in
                    let response = await respond(request)
                    guard let self else { return }
                    self.queue.async { [self] in
                        self.sendRawAndClose(response)
                    }
                }
            case .invalid:
                self.sendAndClose(HTTPResponse(status: 400, reason: "Bad Request"))
            case .incomplete:
                if error != nil || isComplete {
                    self.close()
                } else {
                    self.receiveMore()
                }
            }
        }
    }

    private enum ParseState {
        case incomplete
        case invalid
        case complete(HTTPRequest)
    }

    private func parseBuffer() -> ParseState {
        guard let separatorRange = buffer.range(of: Self.headerSeparator) else {
            return buffer.count > Self.maxHeaderBytes ? .invalid : .incomplete
        }
        let headerData = buffer[..<separatorRange.lowerBound]
        guard let headerText = String(data: headerData, encoding: .utf8) else { return .invalid }
        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return .invalid }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else { return .invalid }
        let method = String(parts[0]).uppercased()
        let path = String(parts[1])

        var headers: [String: String] = [:]
        for line in lines.dropFirst() where !line.isEmpty {
            guard let colon = line.firstIndex(of: ":") else { return .invalid }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[name] = value
        }

        let contentLength: Int
        if let rawLength = headers["content-length"] {
            guard let parsed = Int(rawLength), parsed >= 0 else { return .invalid }
            contentLength = parsed
        } else {
            contentLength = 0
        }

        let bodyStart = separatorRange.upperBound
        let available = buffer.count - bodyStart
        guard available >= contentLength else { return .incomplete }
        let body = Data(buffer[bodyStart..<(bodyStart + contentLength)])
        return .complete(HTTPRequest(method: method, path: path, headers: headers, body: body))
    }

    private func sendAndClose(_ response: HTTPResponse) {
        finished = true
        sendRawAndClose(response)
    }

    private func sendRawAndClose(_ response: HTTPResponse) {
        connection.send(content: response.serialized(), completion: .contentProcessed { [weak self] _ in
            self?.close()
        })
    }

    private func close() {
        finished = true
        connection.stateUpdateHandler = nil
        connection.cancel()
        ended?()
        ended = nil
        retainSelf = nil
    }
}
