import Foundation

/// One RDP connection, from the first byte to the end of the session.
///
/// ```swift
/// let client = RDPClient(configuration: configuration, stream: socket) { certificate in
///     await askTheUser(about: certificate)
/// }
/// try await client.connect()
/// for await event in client.events { ... }
/// ```
///
/// The client keeps the desktop as a framebuffer. ``RDPEvent/picture`` says
/// it has changed; ``takeUpdates()`` hands over what changed, which is also
/// when the server is told the frame has been dealt with, so it never runs
/// further ahead of the screen than two frames.
public actor RDPClient {

    public nonisolated let events: AsyncStream<RDPEvent>
    private let continuation: AsyncStream<RDPEvent>.Continuation

    private var configuration: RDPConfiguration
    private let dial: @Sendable () async throws -> any RDPByteStream
    private(set) var stream: any RDPByteStream = ClosedStream()
    private(set) var inbound = Data()
    private let trust: @Sendable (RDPServerCertificate) async -> Bool

    /// The key exchange that last worked with each server, so a server that
    /// needs RSA key transport is not tried the other way every time.
    private static let keyExchangeByServer = KeyExchangeMemory()

    // What was agreed.
    public private(set) var selectedProtocol: UInt32 = 0
    /// The server's own name, when signing in told it.
    public private(set) var serverName: String?
    private var serverData = ServerData()
    private var userChannel: UInt16 = 0
    private var channelIDs: [String: UInt16] = [:]
    private var shareID: UInt32 = 0
    private var server = Capabilities.Server()

    private enum State { case licensing, waitingForDemandActive, finalizing, active }
    private var state = State.licensing
    private var waitingForActivation: CheckedContinuation<Void, any Error>?

    private var framebuffer: Framebuffer?
    private var palette: [UInt32]?
    private var fastPath = Update.FastPathReader()
    private var pointerCache: [Int: RDPPointer] = [:]
    /// How many pointer shapes are kept. The server is told 25.
    private static let mostPointers = 64
    private var framesToAcknowledge: [UInt32] = []
    private var pictureAnnounced = false
    /// Whether the server marks where its frames begin and end. Without
    /// marks, a picture is whole when the server has sent all it had.
    private var sendsFrameMarkers = false
    private var insideFrame = false
    private var lastErrorInfo: UInt32 = 0
    private var receiveTask: Task<Void, Never>?
    private var hasEnded = false
    private(set) var channelMessages = ChannelMessages()
    private var clipboard: ClipboardChannel?
    private var dynamicChannels: DynamicChannels?
    /// What of this device the session may use.
    private let devices: RDPDevices
    private var sound: [SoundRoute: SoundChannel] = [:]
    private var microphone: MicrophoneChannel?
    /// Hands on what the microphone hears, while a program there records.
    private var recording: Task<Void, Never>?
    private var deviceChannel: DeviceChannel?
    /// The folders that are shared, by the number the server knows each by.
    private var drives: [UInt32: (folder: RDPFolder, files: SharedFolder, shortName: String)] = [:]
    private var lastDrive: UInt32 = 0
    /// The folders that are to be shared.
    private var folders: [RDPFolder]
    /// Where the client says what it is doing, step by step, for whoever is
    /// finding out why a connection does not work. Never passwords.
    private var log: (@Sendable (String) -> Void)?
    public func setLog(_ log: (@Sendable (String) -> Void)?) { self.log = log }

    /// For the probe: sees every bitmap as it arrives, before decoding.
    private var bitmapTap: (@Sendable (Int, Int, Int, Bool, Data) -> Void)?
    package func setBitmapTap(_ tap: (@Sendable (Int, Int, Int, Bool, Data) -> Void)?) { bitmapTap = tap }

    /// Counts of what has arrived, for the statistics a session shows.
    public private(set) var statistics = RDPStatistics()
    private var keyboard = RDPKeyboard()
    private var mouse = RDPMouse()
    private var lastPointer = (x: 0, y: 0)

    /// - Parameters:
    ///   - dial: Opens a byte stream to the server's RDP port. It is called
    ///     again if the server has to be tried with other TLS settings.
    ///   - devices: What of this device the session may use: something to
    ///     play its sound, a microphone, folders.
    ///   - trust: Asked about the server's certificate once TLS is up and
    ///     before anything secret is sent. Answering false ends the attempt.
    public init(
        configuration: RDPConfiguration,
        devices: RDPDevices = RDPDevices(),
        dial: @escaping @Sendable () async throws -> any RDPByteStream,
        trust: @escaping @Sendable (RDPServerCertificate) async -> Bool
    ) {
        self.configuration = configuration
        self.devices = devices
        folders = devices.folders
        self.dial = dial
        self.trust = trust
        var continuation: AsyncStream<RDPEvent>.Continuation!
        events = AsyncStream(bufferingPolicy: .unbounded) { continuation = $0 }
        self.continuation = continuation
    }

    public var desktopSize: (width: Int, height: Int)? {
        framebuffer.map { ($0.width, $0.height) }
    }

    public var keyboardTakesUnicode: Bool { server.takesUnicode }

    // MARK: - Connecting

    /// Negotiates, secures and signs in, and returns once the session is
    /// active and the first picture is on its way.
    public func connect() async throws {
        do {
            // A page pasted by mistake is no name or password, and is longer
            // than the fields they are sent in.
            let account = configuration.account
            guard [account.domain, account.user, configuration.password].allSatisfy({ $0.utf16.count <= 4096 }) else {
                throw RDPError.authenticationFailed(status: nil)
            }
            try await negotiate()
            try await waiting(atMost: patience.answer) { try await $0.connectMCS() }
            try await waiting(atMost: patience.work) { try await $0.startSession() }
        } catch {
            receiveTask?.cancel()
            await stream.close()
            // Nothing more will happen, and whoever reads the events may stop
            // waiting for it.
            hasEnded = true
            continuation.finish()
            letGoOfDevices()
            throw error
        }
    }

    /// How long the server is waited for while a connection is made.
    struct Patience: Sendable {
        /// For what it answers off-hand: the security it takes, TLS, and what
        /// channels there are.
        var answer = Duration.seconds(20)
        /// For what takes it work: checking an account, which it may have to
        /// ask another computer about, or somebody on their phone, and
        /// starting the session.
        var work = Duration.seconds(120)
    }
    private var patience = Patience()
    private var hasGivenUp = false
    func setPatience(_ patience: Patience) { self.patience = patience }

    /// Does a part of connecting that waits for the server, for this long and
    /// no longer. A read cannot be given up on by itself: closing the stream
    /// is what ends it.
    ///
    /// Dialling has limits of its own, and nobody hurries the user when they
    /// are asked about a certificate.
    private func waiting<T>(
        atMost limit: Duration, for step: (isolated RDPClient) async throws -> T
    ) async throws -> T {
        let watch = Task {
            try await Task.sleep(for: limit)
            // The step may have ended while this waited for its turn.
            guard !Task.isCancelled else { return }
            hasGivenUp = true
            await stream.close()
        }
        defer { watch.cancel() }
        do {
            return try await step(self)
        } catch where hasGivenUp {
            throw RDPError.timedOut
        }
    }

    private func negotiate() async throws {
        let server = "\(configuration.host)"
        let first = await Self.keyExchangeByServer.get(server) ?? .modern
        do {
            try await negotiate(keyExchange: first)
        } catch where TLSStream.isKeyUsageFailure(error) {
            await stream.close()
            let other: TLSStream.KeyExchange = first == .modern ? .rsaKeyTransport : .modern
            try await negotiate(keyExchange: other)
            await Self.keyExchangeByServer.set(server, other)
        }
    }

    private func negotiate(keyExchange: TLSStream.KeyExchange) async throws {
        inbound.removeAll()
        try checkNotCancelled()
        stream = try await dial()
        try checkNotCancelled()
        continuation.yield(.phase(.negotiating))
        let selected = try await waiting(atMost: patience.answer) { try await $0.agreeOnSecurity() }
        selectedProtocol = selected.rawValue

        continuation.yield(.phase(.securing))
        let tls = try TLSStream(over: stream, serverName: configuration.host, keyExchange: keyExchange)
        // From here on, closing the connection closes TLS, and TLS what is
        // below it, however far this gets.
        stream = tls
        inbound.removeAll()
        try await waiting(atMost: patience.answer) { _ in try await tls.handshake() }
        let chain = await tls.peerCertificates
        guard let certificate = chain.first else { throw RDPError.tlsFailed("the server sent no certificate") }
        let isTrusted = await trust(RDPServerCertificate(chain: chain, host: configuration.host))
        try checkNotCancelled()
        guard isTrusted else { throw RDPError.certificateRejected }

        if selected.contains(.hybrid) || selected.contains(.hybridEx) {
            continuation.yield(.phase(.authenticating))
            try await waiting(atMost: patience.work) { client in
                try await client.authenticate(certificate: certificate)
                if selected.contains(.hybridEx) { try await client.readAuthorization() }
            }
        }
    }

    /// Asks which kind of security the server takes.
    private func agreeOnSecurity() async throws -> X224.Protocols {
        let hasPassword = !configuration.password.isEmpty
        let protocols: X224.Protocols = hasPassword ? [.ssl, .hybrid, .hybridEx] : [.ssl]
        let cookie = String(configuration.account.user.prefix(9).filter { $0.isASCII && !$0.isWhitespace })
        try await stream.send(X224.connectionRequest(cookie: cookie, protocols: protocols))
        guard case .tpkt(let packet) = try await readFrame() else {
            throw RDPError.malformed("the server answered the connection request with a fast-path PDU")
        }
        let selected: X224.Protocols
        switch try X224.parseConnectionConfirm(packet) {
        case .failed(let reason):
            if !hasPassword, reason == .hybridRequired || reason == .sslWithUserAuthenticationRequired {
                // The server signs people in before anything else: ask.
                throw RDPError.authenticationFailed(status: nil)
            }
            throw RDPError.negotiationFailed(reason)
        case .noNegotiation:
            throw RDPError.negotiationFailed(.sslNotAllowed)
        case .selected(let protocols, _):
            selected = protocols
        }
        guard !selected.isEmpty else {
            // Standard RDP Security: RC4 and a key nobody checks. Not done.
            throw RDPError.negotiationFailed(.sslNotAllowed)
        }
        return selected
    }

    /// Whether the account, once checked, may use Remote Desktop here.
    private func readAuthorization() async throws {
        let result = try await readExactly(4)
        let code = UInt32(result[0]) | UInt32(result[1]) << 8 | UInt32(result[2]) << 16 | UInt32(result[3]) << 24
        guard code == 0 else { throw RDPError.accessDenied }
    }

    /// Ends a connection that was cancelled while it waited for something
    /// other than the server: to be dialled, or for the user to answer. There
    /// was no stream then that closing would have stopped it by.
    private func checkNotCancelled() throws {
        if hasEnded { throw RDPError.connectionClosed }
    }

    /// Network Level Authentication: CredSSP with NTLM.
    private func authenticate(certificate: Data) async throws {
        let account = configuration.account
        var ntlm = NTLMClient(
            user: account.user, domain: account.domain,
            password: configuration.password, workstation: configuration.clientName)
        let publicKey = try Certificate.subjectPublicKey(fromDER: certificate)
        let bindings = try? Certificate.channelBindingsHash(forDER: certificate)

        try await sendCredSSP(CredSSP.Request(version: CredSSP.version, negoToken: ntlm.negotiate()))
        let challenge = try await readCredSSP()
        if let code = challenge.errorCode, code != 0 { throw RDPError.authenticationFailed(status: code) }
        guard let token = challenge.negoToken else {
            throw RDPError.malformed("the server's CredSSP answer has no NTLM challenge")
        }
        let version = min(CredSSP.version, max(2, challenge.version))
        let authenticate = try ntlm.authenticate(
            challenge: token, channelBindings: bindings, targetName: "TERMSRV/\(configuration.host)")
        serverName = ntlm.serverNames[.dnsComputerName] ?? ntlm.serverNames[.nbComputerName]

        let nonce = Hash.random(32)
        let binding = CredSSP.clientKeyBinding(publicKey: publicKey, nonce: nonce, version: version)
        try await sendCredSSP(CredSSP.Request(
            version: version, negoToken: authenticate, pubKeyAuth: try ntlm.seal(binding),
            clientNonce: version >= 5 ? nonce : nil))

        let reply: CredSSP.Request
        do {
            reply = try await readCredSSP()
        } catch RDPError.connectionClosed {
            // Servers before CredSSP 3 hang up on a wrong password.
            throw RDPError.authenticationFailed(status: nil)
        } catch RDPError.tlsFailed {
            throw RDPError.authenticationFailed(status: nil)
        }
        if let code = reply.errorCode, code != 0 { throw RDPError.authenticationFailed(status: code) }
        guard let serverBinding = reply.pubKeyAuth else { throw RDPError.authenticationFailed(status: nil) }
        let opened = try ntlm.unseal(serverBinding)
        guard opened == CredSSP.expectedServerKeyBinding(publicKey: publicKey, nonce: nonce, version: version) else {
            throw RDPError.serverIdentityMismatch
        }

        let credentials = CredSSP.passwordCredentials(
            domain: account.domain, user: account.user, password: configuration.password)
        try await sendCredSSP(CredSSP.Request(version: version, authInfo: try ntlm.seal(credentials)))
    }

    private func connectMCS() async throws {
        continuation.yield(.phase(.startingSession))
        // A Windows server says nothing on the channel for sound without the
        // one for devices, nor the other way round. Both are always there, so
        // that a folder can be shared later on.
        var channels: [ClientData.Channel] = [.devices, .sound]
        if configuration.clipboard { channels.append(.clipboard) }
        channels.append(.dynamic)

        let blocks = ClientData.blocks(
            configuration: configuration, selectedProtocol: X224.Protocols(rawValue: selectedProtocol),
            channels: channels)
        try await sendX224(MCS.connectInitial(gccUserData: MCS.conferenceCreateRequest(clientData: blocks)))
        serverData = try ServerData.parse(try MCS.parseConnectResponse(try await readX224()))
        guard serverData.encryptionMethod == 0 else {
            throw RDPError.unsupported("Standard RDP Security encryption")
        }
        for (index, channel) in channels.enumerated() where index < serverData.channelIDs.count {
            let id = serverData.channelIDs[index]
            if id != 0 { channelIDs[channel.name] = id }
        }

        try await sendX224(MCS.erectDomainRequest)
        try await sendX224(MCS.attachUserRequest)
        guard case .attachUserConfirm(0, let user?) = try MCS.parseDomainPDU(try await readX224()) else {
            throw RDPError.malformed("the server did not attach the user")
        }
        userChannel = user

        if !serverData.skipsChannelJoin {
            let joins = [userChannel, serverData.ioChannel] + serverData.channelIDs.filter { $0 != 0 }
            for channel in joins {
                try await sendX224(MCS.channelJoinRequest(user: userChannel, channel: channel))
                guard case .channelJoinConfirm(0, _) = try MCS.parseDomainPDU(try await readX224()) else {
                    throw RDPError.malformed("the server did not let the client join channel \(channel)")
                }
            }
        }
        if let id = channelIDs["cliprdr"] {
            clipboard = ClipboardChannel(channel: id)
        }
        if let id = channelIDs["drdynvc"] {
            var listeners: Set<String> = []
            if devices.microphone != nil { listeners.insert(MicrophoneChannel.name) }
            if devices.player != nil { listeners.insert(SoundChannel.dynamicName) }
            dynamicChannels = DynamicChannels(channel: id, listeners: listeners)
        }
        if let id = channelIDs[SoundChannel.name], devices.player != nil {
            sound[.channel(id)] = SoundChannel()
        }
        if let id = channelIDs["rdpdr"] {
            deviceChannel = DeviceChannel(channel: id, clientName: configuration.clientName)
        }
    }

    /// Hands over the account, and waits until the session is active.
    private func startSession() async throws {
        try await sendIO(ClientData.clientInfo(
            configuration: configuration, autoLogon: true,
            playsSound: devices.player != nil, recordsSound: devices.microphone != nil))
        receiveTask = Task { await self.receiveLoop() }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            if state == .active || hasEnded {
                continuation.resume()
            } else {
                waitingForActivation = continuation
            }
        }
        if hasEnded { throw RDPError.connectionClosed }
    }

    // MARK: - Receiving

    private func receiveLoop() async {
        do {
            while !Task.isCancelled {
                switch try await readFrame() {
                case .fastPath(let header, let body):
                    guard header & 0x80 == 0 else {
                        throw RDPError.unsupported("encrypted fast-path output")
                    }
                    for update in try fastPath.read(body) {
                        try await apply(update)
                    }
                case .tpkt(let packet):
                    try await handle(MCS.parseDomainPDU(try X224.parseData(packet)))
                }
            }
        } catch {
            log?("receiving ended: \(error)")
            // An error that is not the client's own is the stream's, which
            // was lost.
            var reason = error as? RDPError ?? .connectionClosed
            if hasGivenUp { reason = .timedOut }
            // A server that says why it is ending a session may then just
            // close the connection.
            if reason == .connectionClosed, lastErrorInfo != 0 {
                reason = .ended(reason: lastErrorInfo)
            }
            finish(reason)
        }
    }

    private func handle(_ pdu: MCS.DomainPDU) async throws {
        switch pdu {
        case .sendDataIndication(let channel, let data):
            if channel == serverData.ioChannel {
                try await handleIO(data)
            } else {
                try await handleVirtualChannel(channel, data)
            }
        case .disconnectProviderUltimatum:
            throw lastErrorInfo != 0 ? RDPError.ended(reason: lastErrorInfo) : RDPError.connectionClosed
        default:
            break
        }
    }

    private func handleIO(_ data: Data) async throws {
        if state == .licensing, Licensing.isLicensing(data) {
            switch try Licensing.parse(data) {
            case .done: state = .waitingForDemandActive
            case .licenceRequested: throw RDPError.licensingRequired
            }
            return
        }
        for pdu in try SharePDU.parse(data) {
            switch pdu {
            case .demandActive(let demand):
                try await confirm(demand)
            case .deactivateAll:
                state = .waitingForDemandActive
            case .data(let type, let body):
                try await handleData(type, body)
            case .redirect:
                throw RDPError.redirected
            case .other:
                break
            }
        }
    }

    private func confirm(_ demand: SharePDU.DemandActive) async throws {
        let width = max(1, demand.capabilities.desktopWidth), height = max(1, demand.capabilities.desktopHeight)
        guard Framebuffer.canHold(width: width, height: height) else {
            throw RDPError.malformed("a desktop of \(width) by \(height) pixels")
        }
        shareID = demand.shareID
        server = demand.capabilities
        statistics.sessionBitsPerPixel = server.bitsPerPixel
        statistics.serverSurfaceCommands = server.surfaceCommands
        statistics.serverFrameAcknowledge = server.supportsFrameAcknowledge
        keyboard.takesUnicode = server.takesUnicode
        let capabilities = Capabilities.client(
            width: width, height: height, keyboardLayout: configuration.keyboardLayout)
        fastPath.makeRoom(forUpdatesOf: Capabilities.largestUpdate(width: width, height: height))
        // These five belong together.
        isConfirming = true
        defer {
            isConfirming = false
            waitingForConfirm.forEach { $0.resume() }
            waitingForConfirm.removeAll()
        }
        try await sendIO(SharePDU.confirmActive(shareID: shareID, source: userChannel, capabilities: capabilities))
        try await sendIO(SharePDU.synchronize(shareID: shareID, source: userChannel))
        try await sendIO(SharePDU.controlAction(SharePDU.cooperate, shareID: shareID, source: userChannel))
        try await sendIO(SharePDU.controlAction(SharePDU.requestControl, shareID: shareID, source: userChannel))
        try await sendIO(SharePDU.fontList(shareID: shareID, source: userChannel))
        if framebuffer?.width != width || framebuffer?.height != height {
            framebuffer = Framebuffer(width: width, height: height)
        }
        state = .finalizing
    }

    /// Whether the messages that take up a desktop are on their way out, and
    /// the parts of a text that wait until they are.
    private var isConfirming = false
    private var waitingForConfirm: [CheckedContinuation<Void, Never>] = []

    private func becameActive() async throws {
        guard state != .active, let framebuffer else { return }
        state = .active
        continuation.yield(.desktop(width: framebuffer.width, height: framebuffer.height))
        // A synchronize event also lets go of every key on the server, so
        // what is still held is pressed again.
        let events = [.synchronize(toggles: keyboard.locks)] + missedReleases + keyboard.pressedModifiers
        missedReleases.removeAll()
        // A text that is being typed in waits for this, and not the other way
        // round: no picture is read until this has been sent.
        if inputBusy { try await transmit(events) } else { try await sendInput(events) }
        pausedInput?.resume()
        pausedInput = nil
        if let waiter = waitingForActivation {
            waitingForActivation = nil
            waiter.resume()
        }
    }

    private func handleData(_ type: UInt8, _ body: Data) async throws {
        switch SharePDU.DataType(rawValue: type) {
        case .fontMap:
            try await becameActive()
        case .update:
            try await apply(Update.parseSlowPathUpdate(body))
        case .pointer:
            try await apply(Update.parseSlowPathPointer(body))
        case .setErrorInfo:
            var r = WireReader(body)
            let info = try r.u32le("the error info")
            if info != 0 { lastErrorInfo = info }
        case .playSound:
            continuation.yield(.bell)
        default:
            break
        }
    }

    private func apply(_ update: Update) async throws {
        switch update {
        case .bitmaps(let bitmaps):
            guard framebuffer != nil else { return }
            for bitmap in bitmaps {
                bitmapTap?(bitmap.width, bitmap.height, bitmap.bitsPerPixel, bitmap.compressed, bitmap.data)
                statistics.bitmaps += 1
                statistics.bitmapBytes += bitmap.data.count
                statistics.bitsPerPixel[bitmap.bitsPerPixel, default: 0] += 1
                if bitmap.compressed, bitmap.bitsPerPixel == 32, let header = bitmap.data.first {
                    statistics.planarHeaders[header, default: 0] += 1
                }
                guard let pixels = try decode(bitmap) else { continue }
                framebuffer!.blit(pixels, sourceWidth: bitmap.width, to: RDPRect(
                    x: bitmap.destination.x, y: bitmap.destination.y,
                    width: min(bitmap.destination.width, bitmap.width),
                    height: min(bitmap.destination.height, bitmap.height)))
            }
        case .palette(let colours):
            palette = colours
        case .surfaceBits(let destination, let codec, let bitsPerPixel, let width, let height, let data):
            guard framebuffer != nil, codec == 0, bitsPerPixel == 32, data.count >= width * height * 4 else { return }
            framebuffer!.blit(Array(data), sourceWidth: width, to: RDPRect(
                x: destination.x, y: destination.y, width: min(destination.width, width), height: min(destination.height, height)))
        case .frameMarker(let begins, let frame):
            statistics.frameMarkers += 1
            sendsFrameMarkers = true
            insideFrame = begins
            if !begins {
                framesToAcknowledge.append(frame)
                announcePicture()
            }
        case .pointerHidden:
            continuation.yield(.pointer(.hidden))
        case .pointerDefault:
            continuation.yield(.pointer(.systemDefault))
        case .pointer(let pointer, let index):
            // The app keeps shapes by this number too, so one that is out of
            // bounds is not passed on either.
            guard index < Self.mostPointers else { break }
            pointerCache[index] = pointer
            continuation.yield(.pointer(.shape(pointer, cacheIndex: index)))
        case .cachedPointer(let index):
            if let pointer = pointerCache[index] {
                continuation.yield(.pointer(.shape(pointer, cacheIndex: index)))
            }
        case .pointerPosition, .ignored:
            break
        }
    }

    /// - Returns: Nothing for a bitmap larger than the desktop.
    private func decode(_ bitmap: Update.Bitmap) throws -> [UInt8]? {
        // A bitmap may be padded beyond what it draws, but it is not larger
        // than the desktop. A few bytes can say they are 65535 pixels each
        // way, and room is made for all of them before they are decoded.
        func largest(_ side: Int) -> Int { (side + 63) & ~63 }
        guard let desktop = desktopSize,
              bitmap.width <= largest(desktop.width), bitmap.height <= largest(desktop.height)
        else { return nil }
        if bitmap.compressed {
            if bitmap.bitsPerPixel == 32 {
                return try PlanarCodec.decode(bitmap.data, width: bitmap.width, height: bitmap.height, bottomUp: true)
            }
            return try InterleavedCodec.decode(
                bitmap.data, width: bitmap.width, height: bitmap.height,
                bitsPerPixel: bitmap.bitsPerPixel, palette: palette)
        }
        return try InterleavedCodec.decodeUncompressed(
            bitmap.data, width: bitmap.width, height: bitmap.height,
            bitsPerPixel: bitmap.bitsPerPixel, palette: palette)
    }

    private func announcePicture() {
        guard !pictureAnnounced, framebuffer?.hasDamage == true || !framesToAcknowledge.isEmpty else { return }
        pictureAnnounced = true
        continuation.yield(.picture)
    }

    /// What changed in the picture since the last call: rectangles and their
    /// pixels, BGRA, top row first. Taking them tells the server those
    /// frames are done with.
    public func takeUpdates() async -> [(RDPRect, Data)] {
        pictureAnnounced = false
        let updates = framebuffer?.takeDamage() ?? []
        statistics.updatesTaken += 1
        statistics.rectanglesTaken += updates.count
        if !framesToAcknowledge.isEmpty {
            let frames = framesToAcknowledge
            framesToAcknowledge.removeAll()
            if server.supportsFrameAcknowledge, state == .active, let last = frames.last {
                try? await sendIO(SharePDU.frameAcknowledge(shareID: shareID, source: userChannel, frame: last))
            }
        }
        return updates
    }

    /// The whole picture as it is now, for a still of the session.
    public func snapshot() -> (width: Int, height: Int, bgra: [UInt8])? {
        framebuffer.map { ($0.width, $0.height, $0.pixels) }
    }

    // MARK: - Virtual channels

    private func handleVirtualChannel(_ channel: UInt16, _ data: Data) async throws {
        var r = WireReader(data)
        let totalLength = Int(try r.u32le("a channel PDU header"))
        let flags = try r.u32le("a channel PDU header")
        // Only these were asked for, and only they are listened to.
        let listened = [clipboard?.channel, dynamicChannels?.channel, deviceChannel?.channel]
        guard listened.contains(channel) || sound[.channel(channel)] != nil,
              let message = channelMessages.add(r.rest(), total: totalLength, flags: flags, on: channel)
        else { return }

        switch channel {
        case clipboard?.channel:
            let (replies, text) = try clipboard!.receive(message.data, isCutShort: message.isCutShort)
            for reply in replies { sendChannel(channel, reply, showProtocol: true) }
            if let text { continuation.yield(.clipboardText(text)) }
        case dynamicChannels?.channel:
            for event in try dynamicChannels!.receive(message.data) { try handle(event) }
            flushDisplayLayout()
        case deviceChannel?.channel:
            guard !message.isCutShort else { break }
            for event in try deviceChannel!.receive(message.data) { handle(event) }
            await waitForFiles()
            return
        default:
            try receiveSound(message.data, on: .channel(channel))
        }
        // A server asks for a text once and waits for it. One that asks over
        // and over would have the client keep a copy for every time.
        await waitForRoom(on: channel)
    }

    /// The last message on its way out on each channel.
    private var lastMessage: [UInt16: Task<Void, any Error>] = [:]
    /// How much of what is on its way out on each still waits for its turn.
    private var queued: [UInt16: Int] = [:]
    var queuedBytes: Int { queued.values.reduce(0, +) }
    /// Whoever has more to send, while that is too much.
    private var waitingForRoom: [CheckedContinuation<Void, Never>] = []

    private func waitForRoom(on channel: UInt16, below limit: Int = 1 << 20) async {
        while queued[channel, default: 0] > limit {
            await withCheckedContinuation { waitingForRoom.append($0) }
        }
    }

    /// Sends a message on a static virtual channel once those before it have
    /// gone, as the chunks of one must not come between those of another.
    ///
    /// Nobody has to wait for it. A long text takes a while to go up, and
    /// meanwhile pictures are to be read, and keys to go between its chunks.
    @discardableResult
    private func sendChannel(_ channel: UInt16, _ message: [UInt8], showProtocol: Bool = false) -> Task<Void, any Error> {
        let previous = lastMessage[channel]
        let size = message.count + 1024     // and what it takes to keep it
        queued[channel, default: 0] += size
        let sending = Task {
            let before = await previous?.result
            queued[channel]! -= size
            let waiting = waitingForRoom
            waitingForRoom.removeAll()
            for sender in waiting { sender.resume() }
            // One that failed did so for good: the connection is lost, which
            // the receive loop finds out as well.
            try before?.get()
            try await sendInChunks(message, on: channel, showProtocol: showProtocol)
        }
        lastMessage[channel] = sending
        return sending
    }

    private func sendInChunks(_ message: [UInt8], on channel: UInt16, showProtocol: Bool) async throws {
        let chunkSize = Int(server.virtualChannelChunkSize)
        var offset = 0
        repeat {
            // Several at a time, as a chunk is a tenth of what one TLS record
            // holds. A key does not wait for more than that.
            var chunks = Data(capacity: Self.mostTogether + chunkSize)
            repeat {
                let end = min(message.count, offset + chunkSize)
                var flags: UInt32 = 0
                if offset == 0 { flags |= 0x01 }
                if end == message.count { flags |= 0x02 }
                if showProtocol { flags |= 0x10 }
                var w = WireWriter(capacity: end - offset + 8)
                w.u32le(UInt32(message.count))
                w.u32le(flags)
                w.bytes(message[offset..<end])
                chunks.append(X224.data(MCS.sendDataRequest(user: userChannel, channel: channel, Array(w.data))))
                offset = end
            } while offset < message.count && chunks.count + chunkSize <= Self.mostTogether
            while isConfirming {
                await withCheckedContinuation { waitingForConfirm.append($0) }
            }
            statistics.bytesSent += chunks.count
            try await stream.send(chunks)
        } while offset < message.count
    }
    /// How many bytes of a long message go out in one piece.
    private static let mostTogether = 16 << 10

    // MARK: - Sound

    /// The channel that sound comes on.
    private enum SoundRoute: Hashable {
        case channel(UInt16)
        case dynamicChannel
    }

    private func receiveSound(_ message: Data, on route: SoundRoute) throws {
        guard let player = devices.player, sound[route] != nil else { return }
        for event in try sound[route]!.receive(message, canPlay: player.canPlay) {
            switch event {
            case .reply(let reply):
                log?("sound: \(route): \(sound[route]!.formats.count) kinds can be played")
                sendSound(reply, on: route)
            case .piece(let piece):
                statistics.soundPieces += 1
                statistics.soundBytes += piece.data.count
                let delay = player.play(piece.data, format: piece.format, time: piece.time)
                let milliseconds = min(max(0, delay / .milliseconds(1)), 10_000)
                sendSound(SoundChannel.confirm(piece, after: Int(milliseconds)), on: route)
            case .stopped:
                player.pause()
            }
        }
    }

    private func sendSound(_ message: [UInt8], on route: SoundRoute) {
        switch route {
        case .channel(let channel): sendChannel(channel, message)
        case .dynamicChannel: sendDynamic(message, on: SoundChannel.dynamicName)
        }
    }

    private func handle(_ event: DynamicChannels.Event) throws {
        guard let channel = dynamicChannels?.channel else { return }
        switch event {
        case .reply(let reply):
            sendChannel(channel, reply)
        case .opened(MicrophoneChannel.name):
            log?("microphone: opened")
            microphone = MicrophoneChannel()
        case .message(MicrophoneChannel.name, let message):
            guard let source = devices.microphone, microphone != nil else { return }
            for event in try microphone!.receive(message, canRecord: source.canRecord) {
                switch event {
                case .reply(let reply): sendDynamic(reply, on: MicrophoneChannel.name)
                case .record(let format, let samples): record(from: source, format, samplesInPiece: samples)
                }
            }
        case .closed(MicrophoneChannel.name):
            log?("microphone: closed")
            microphone = nil
            endRecording()
        case .opened(SoundChannel.dynamicName):
            sound[.dynamicChannel] = SoundChannel()
        case .message(SoundChannel.dynamicName, let message):
            try receiveSound(message, on: .dynamicChannel)
        case .closed(SoundChannel.dynamicName):
            if sound.removeValue(forKey: .dynamicChannel) != nil { devices.player?.pause() }
        case .refused(let name):
            log?("dynamic channel refused: \(name)")
        case .opened, .message, .closed:
            break
        }
    }

    private func sendDynamic(_ message: [UInt8], on name: String) {
        guard let dynamicChannels else { return }
        for part in dynamicChannels.message(message, on: name) { sendChannel(dynamicChannels.channel, part) }
    }

    /// Records until the channel is closed, or a program there wants it
    /// another way.
    private func record(from source: any RDPMicrophone, _ format: RDPSoundFormat, samplesInPiece: Int) {
        log?("microphone: records \(format) in pieces of \(samplesInPiece)")
        recording?.cancel()
        // What cannot be sent in time is dropped, the oldest first: who
        // listens wants to hear what is said now.
        let mostPieces = max(4, format.samplesPerSecond / samplesInPiece / 4)
        let (pieces, continuation) = AsyncStream.makeStream(of: Data.self, bufferingPolicy: .bufferingNewest(mostPieces))
        recording = Task {
            let started = await source.start(format: format, samplesInPiece: samplesInPiece) { continuation.yield($0) }
            guard !Task.isCancelled else { return }
            log?("microphone: \(started ? "started" : "may not record")")
            sendDynamic(MicrophoneChannel.opened(started), on: MicrophoneChannel.name)
            guard started else { return }
            for await piece in pieces {
                guard let channel = dynamicChannels?.channel, !Task.isCancelled else { return }
                await waitForRoom(on: channel, below: 16 << 10)
                guard !Task.isCancelled else { return }
                statistics.recordedBytes += piece.count
                for message in MicrophoneChannel.sound(piece) { sendDynamic(message, on: MicrophoneChannel.name) }
            }
        }
    }

    private func endRecording() {
        guard let recording else { return }
        recording.cancel()
        self.recording = nil
        devices.microphone?.stop()
    }

    // MARK: - Folders

    private func handle(_ event: DeviceChannel.Event) {
        guard let channel = deviceChannel?.channel else { return }
        switch event {
        case .reply(let reply):
            sendChannel(channel, reply)
        case .restarted:
            letGoOfDrives()
        case .ready:
            log?("folders: the server \(deviceChannel!.takesFolders ? "takes" : "does not take") them")
            shareFolders()
        case .answered(let device, let status):
            log?("folders: drive \(device) answered with \(String(status.code, radix: 16))")
            guard status != .success, let drive = drives.removeValue(forKey: device) else { return }
            drive.files.close()
            continuation.yield(.folderNotShared(drive.folder, .refused))
        case .request(let request, let device, let file, let completion):
            // What a drive that is gone is still asked for goes unanswered.
            guard let drive = drives[device] else { return }
            answer(request, on: file, of: drive.files) { DeviceChannel.completion(device: device, completion: completion, $0) }
        }
    }

    /// Shares these folders and no others, from now on.
    public func share(_ folders: [RDPFolder]) {
        self.folders = folders
        guard deviceChannel?.takesDevices == true, !hasEnded else { return }
        let gone = drives.filter { !folders.contains($0.value.folder) }
        if let channel = deviceChannel?.channel, !gone.isEmpty {
            sendChannel(channel, DeviceChannel.remove(gone.keys.sorted()))
        }
        for (device, drive) in gone {
            drives[device] = nil
            drive.files.close()
        }
        shareFolders()
    }

    /// Tells the server of the folders it does not have yet.
    private func shareFolders() {
        guard let deviceChannel, deviceChannel.takesDevices else { return }
        var announced: [(device: UInt32, name: String, shortName: String)] = []
        for folder in folders where !drives.values.contains(where: { $0.folder == folder }) {
            guard deviceChannel.takesFolders else {
                continuation.yield(.folderNotShared(folder, .refused))
                continue
            }
            // Two folders may have one name here, but not two drives there.
            let wanted = DeviceChannel.driveName(folder.name)
            let names = drives.values.map(\.files.name)
            var name = wanted, count = 1
            while names.contains(where: { DriveName.isSame($0, name) }) {
                count += 1
                name = "\(wanted) \(count)"
            }
            do {
                let files = try SharedFolder(path: folder.path, name: name, isReadOnly: folder.isReadOnly)
                let shortName = DeviceChannel.shortName(of: name, besides: drives.values.map(\.shortName))
                lastDrive += 1
                drives[lastDrive] = (folder, files, shortName)
                announced.append((lastDrive, name, shortName))
            } catch {
                log?("folders: one cannot be opened: \(String(error.code, radix: 16))")
                continuation.yield(.folderNotShared(folder, .cannotBeOpened))
            }
        }
        if !announced.isEmpty { sendChannel(deviceChannel.channel, DeviceChannel.announce(announced)) }
    }

    /// How much the requests that are being answered hold in memory.
    private var fileBytes = 0
    /// The receive loop, while that is too much.
    private var waitingForFiles: CheckedContinuation<Void, Never>?
    private static let mostFileBytes = 32 << 20

    /// Answers a request about a file, whenever the disk has. Requests about
    /// others, and the picture, do not wait for it.
    private func answer(
        _ request: DriveRequest, on file: UInt32, of drive: SharedFolder, _ message: @escaping (DriveAnswer) -> [UInt8]
    ) {
        statistics.fileRequests += 1
        let size: Int
        switch request {
        case .read(let length, _): size = min(length, SharedFolder.largestRead)
        case .write(let data, _): size = data.count
        // It may be watched for as long as the session lasts.
        case .notifyChange: size = 0
        default: size = 1024
        }
        fileBytes += size
        Task {
            let answer = await drive.perform(request, on: file)
            if let channel = deviceChannel?.channel, !hasEnded {
                log?("file \(file): \(request.summary) \(answer.status == .success ? "ok" : String(answer.status.code, radix: 16))")
                _ = await sendChannel(channel, message(answer)).result
            }
            fileBytes -= size
            waitingForFiles?.resume()
            waitingForFiles = nil
        }
    }

    /// Waits while the server asks for more than there is room for. One that
    /// waits for its answers never comes to that.
    private func waitForFiles() async {
        while fileBytes > Self.mostFileBytes, !hasEnded {
            await withCheckedContinuation { waitingForFiles = $0 }
        }
    }

    private func letGoOfDrives() {
        for drive in drives.values { drive.files.close() }
        drives.removeAll()
    }

    private func letGoOfDevices() {
        endRecording()
        letGoOfDrives()
        devices.player?.stop()
    }

    // MARK: - Input

    /// How long Windows needs between a character typed as Unicode and the
    /// key before or after it.
    ///
    /// A Unicode key reaches a Windows program as a VK_PACKET message whose
    /// character the system keeps aside until the program translates it.
    /// Several in quick succession overwrite one another there, so each one
    /// that arrives before the last was read becomes the last one's
    /// character, and keys sent by scan code overtake them. Typing by hand is
    /// slower than this; typed-in text is held to it.
    public static let unicodeInterval: Duration = .milliseconds(30)

    private var lastKeyDown: (at: ContinuousClock.Instant, unicode: Bool)?
    /// What was let go of while the server made its desktop again and took no
    /// input. A press is dropped then: what it was meant for may have moved.
    private var missedReleases: [RDPInputEvent] = []
    /// A text that was being typed in then, and goes on afterwards.
    private var pausedInput: CheckedContinuation<Void, Never>?
    private var inputBusy = false
    private var inputWaiting: [CheckedContinuation<Void, Never>] = []

    /// Sends input events, in order, as few PDUs as keep them apart where
    /// they must be.
    public func sendInput(_ events: [RDPInputEvent]) async throws {
        guard state == .active else {
            missedReleases += events.filter(\.isRelease)
            return
        }
        guard !events.isEmpty else { return }
        if inputBusy {
            await withCheckedContinuation { inputWaiting.append($0) }
        } else {
            inputBusy = true
        }
        defer {
            if inputWaiting.isEmpty { inputBusy = false } else { inputWaiting.removeFirst().resume() }
        }

        var batch: [RDPInputEvent] = []
        for event in events {
            var keyDown: Bool?   // nil: not a key going down; else whether Unicode
            switch event {
            case .unicode(_, let released): keyDown = released ? nil : true
            case .scancode(_, _, let released), .scancodeExtended1(_, let released): keyDown = released ? nil : false
            default: break
            }
            if let unicode = keyDown, let last = lastKeyDown, unicode || last.unicode {
                let due = last.at + Self.unicodeInterval
                if due > .now {
                    try await transmitInTurn(batch)
                    batch.removeAll()
                    try await Task.sleep(until: due, clock: .continuous)
                }
            }
            batch.append(event)
            if let unicode = keyDown {
                lastKeyDown = (.now, unicode)
            }
        }
        try await transmitInTurn(batch)
    }

    private func transmitInTurn(_ events: [RDPInputEvent]) async throws {
        while state != .active, !hasEnded {
            await withCheckedContinuation { pausedInput = $0 }
        }
        try await transmit(events)
    }

    private func transmit(_ events: [RDPInputEvent]) async throws {
        var rest = events[...]
        while !rest.isEmpty {
            let events = Array(rest.prefix(InputPDU.mostEvents))
            rest = rest.dropFirst(InputPDU.mostEvents)
            log?("input: \(events)")
            if server.takesFastPathInput {
                let pdu = InputPDU.fastPath(events)
                statistics.bytesSent += pdu.count
                try await stream.send(pdu)
            } else {
                try await sendIO(SharePDU.data(
                    .input, shareID: shareID, source: userChannel, InputPDU.slowPathBody(events)))
            }
        }
    }

    /// Input as an RFB client names it.
    public enum Input: Sendable, Equatable {
        /// A key by its X11 keysym, and by its place when that is known.
        case key(keysym: UInt32, down: Bool, macKeyCode: UInt16?)
        /// The pointer, with an RFB button mask.
        case pointer(buttonMask: UInt8, x: Int, y: Int)
        /// Wheel turns in 1/120ths of a notch, positive away from the user
        /// and to the right.
        case wheel(vertical: Int, horizontal: Int, x: Int, y: Int)
    }

    /// Sends input in order. With `keysByPosition`, keys go by their place
    /// on the keyboard and the server's layout decides what they type.
    public func send(_ inputs: [Input], keysByPosition: Bool = false) async throws {
        keyboard.byPosition = keysByPosition
        var events: [RDPInputEvent] = []
        for input in inputs {
            switch input {
            case let .key(keysym, down, macKeyCode):
                events += keyboard.key(keysym, down: down, macKeyCode: macKeyCode)
            case let .pointer(mask, x, y):
                lastPointer = (x, y)
                // Shift-click selects: a held-back Shift goes first.
                if mask != mouse.buttonMask { events += keyboard.sendHeldBackModifiers() }
                events += mouse.pointer(buttonMask: mask, x: x, y: y)
            case let .wheel(vertical, horizontal, x, y):
                lastPointer = (x, y)
                events += keyboard.sendHeldBackModifiers()
                events += mouse.wheel(vertical: vertical, horizontal: horizontal, x: x, y: y)
            }
        }
        try await sendInput(events)
    }

    /// A key, named the RFB way.
    public func key(_ keysym: UInt32, down: Bool, macKeyCode: UInt16? = nil, byPosition: Bool = false) async throws {
        keyboard.byPosition = byPosition
        try await sendInput(keyboard.key(keysym, down: down, macKeyCode: macKeyCode))
    }

    /// The pointer, with an RFB button mask.
    public func pointer(buttonMask: UInt8, x: Int, y: Int) async throws {
        lastPointer = (x, y)
        let modifiers = buttonMask != mouse.buttonMask ? keyboard.sendHeldBackModifiers() : []
        try await sendInput(modifiers + mouse.pointer(buttonMask: buttonMask, x: x, y: y))
    }

    /// Wheel turns in 1/120ths of a notch, positive away from the user.
    public func wheel(vertical: Int, horizontal: Int, x: Int, y: Int) async throws {
        lastPointer = (x, y)
        try await sendInput(keyboard.sendHeldBackModifiers() + mouse.wheel(vertical: vertical, horizontal: horizontal, x: x, y: y))
    }

    /// Lets go of every key and button, so nothing stays stuck.
    public func releaseAll() async throws {
        try await sendInput(keyboard.releaseAll() + mouse.releaseAll(x: lastPointer.x, y: lastPointer.y))
    }

    // MARK: - Clipboard and desktop size

    /// Offers text on the local clipboard to the server.
    public func setClipboard(text: String) async throws {
        guard let channel = clipboard?.channel, var clipboard else { return }
        let messages = clipboard.offer(text: text)
        self.clipboard = clipboard
        for message in messages { sendChannel(channel, message, showProtocol: true) }
    }

    /// Asks the server for a desktop of this size, where it can resize one.
    public func requestDesktopSize(width: Int, height: Int, scalePercent: Int) async throws {
        let size = RDPConfiguration.usableSize(width: width, height: height)
        configuration.desktopWidth = size.width
        configuration.desktopHeight = size.height
        configuration.desktopScaleFactor = scalePercent
        dynamicChannels?.wantLayout(
            width: size.width, height: size.height, scalePercent: scalePercent,
            deviceScale: RDPConfiguration.deviceScaleFactor(forPercent: scalePercent))
        flushDisplayLayout()
    }

    /// Whether the server has said it can resize the desktop to a size asked for.
    public var canResizeDesktop: Bool { dynamicChannels?.displayControlIsOpen == true }

    private func flushDisplayLayout() {
        guard let channel = dynamicChannels?.channel, var dynamic = dynamicChannels else { return }
        let messages = dynamic.takeLayoutMessages()
        dynamicChannels = dynamic
        for message in messages { sendChannel(channel, message, showProtocol: false) }
    }

    // MARK: - Ending

    /// Ends the session the way a client should: the server keeps it for a
    /// later connection, as when a Remote Desktop window is closed.
    public func disconnect() async {
        guard !hasEnded else { return }
        if state == .active {
            // The goodbye waits for text that is still being typed, and for
            // ever when the server has stopped reading. Closing the connection
            // is what lets go of it.
            let limit = Task {
                try await Task.sleep(for: .seconds(1))
                finish(nil)
            }
            try? await sendInput(keyboard.releaseAll() + mouse.releaseAll(x: lastPointer.x, y: lastPointer.y))
            // MCS Disconnect Provider Ultimatum, reason user-requested.
            try? await sendX224([0x21, 0x80])
            limit.cancel()
        }
        finish(nil)
    }

    private func finish(_ error: RDPError?) {
        guard !hasEnded else { return }
        hasEnded = true
        receiveTask?.cancel()
        if let waiter = waitingForActivation {
            waitingForActivation = nil
            waiter.resume(throwing: error ?? RDPError.connectionClosed)
        }
        pausedInput?.resume()
        pausedInput = nil
        letGoOfDevices()
        waitingForFiles?.resume()
        waitingForFiles = nil
        continuation.yield(.ended(error))
        continuation.finish()
        let stream = self.stream
        Task { await stream.close() }
    }

    // MARK: - Reading and writing

    private func readFrame() async throws -> PDUFramer.Frame {
        while true {
            if let frame = try PDUFramer.nextFrame(in: &inbound) { return frame }
            // Everything that has arrived has been drawn: a server that does
            // not mark frames has finished one for now.
            if state == .active, !insideFrame { announcePicture() }
            let chunk = try await stream.read(upTo: 256 * 1024)
            statistics.bytesReceived += chunk.count
            inbound.append(arrived: chunk)
        }
    }

    private func readExactly(_ count: Int) async throws -> Data {
        while inbound.count < count {
            inbound.append(arrived: try await stream.read(upTo: max(4096, count - inbound.count)))
        }
        let result = Data(inbound.prefix(count))
        inbound.removeFirst(count)
        return result
    }

    private func readX224() async throws -> Data {
        guard case .tpkt(let packet) = try await readFrame() else {
            throw RDPError.malformed("a fast-path PDU during the connection sequence")
        }
        return try X224.parseData(packet)
    }

    private func readCredSSP() async throws -> CredSSP.Request {
        while true {
            if let message = try PDUFramer.nextDER(in: &inbound) {
                let request = try CredSSP.Request.decode(message)
                log?("CredSSP in: version \(request.version), token \(request.negoToken?.count ?? 0), "
                     + "pubKeyAuth \(request.pubKeyAuth?.count ?? 0), error \(request.errorCode.map { String(format: "0x%08X", $0) } ?? "none")")
                return request
            }
            let chunk = try await stream.read(upTo: 16 * 1024)
            log?("CredSSP read \(chunk.count) bytes: \(chunk.prefix(8).hex)")
            inbound.append(arrived: chunk)
        }
    }

    private func sendCredSSP(_ request: CredSSP.Request) async throws {
        log?("CredSSP out: version \(request.version), token \(request.negoToken?.count ?? 0), "
             + "pubKeyAuth \(request.pubKeyAuth?.count ?? 0), authInfo \(request.authInfo?.count ?? 0)")
        try await stream.send(Data(request.encoded()))
    }

    private func sendX224(_ payload: [UInt8]) async throws {
        let packet = X224.data(payload)
        statistics.bytesSent += packet.count
        try await stream.send(packet)
    }

    private func sendIO(_ payload: [UInt8]) async throws {
        try await sendX224(MCS.sendDataRequest(user: userChannel, channel: serverData.ioChannel, payload))
    }
}

/// A stream before the first dial: nothing to read or write.
private struct ClosedStream: RDPByteStream {
    func read(upTo _: Int) async throws -> Data { throw RDPError.connectionClosed }
    func send(_: Data) async throws { throw RDPError.connectionClosed }
    func close() async {}
}

private actor KeyExchangeMemory {
    private var byServer: [String: TLSStream.KeyExchange] = [:]
    func get(_ server: String) -> TLSStream.KeyExchange? { byServer[server] }
    func set(_ server: String, _ value: TLSStream.KeyExchange) { byServer[server] = value }
}

/// What a session has received, for diagnostics.
public struct RDPStatistics: Sendable, Equatable {
    public var bitmaps = 0
    public var bitmapBytes = 0
    public var bitsPerPixel: [Int: Int] = [:]
    public var frameMarkers = 0
    /// Planar format headers seen: colour loss level, subsampling, run
    /// length, no alpha.
    public var planarHeaders: [UInt8: Int] = [:]
    public var sessionBitsPerPixel = 0
    /// What has crossed the connection inside TLS, both ways.
    public var bytesReceived = 0
    public var bytesSent = 0
    /// Picture updates handed over.
    public var updatesTaken = 0
    public var rectanglesTaken = 0
    public var serverSurfaceCommands: UInt32 = 0
    public var serverFrameAcknowledge = false
    /// Sound that came, and sound that was recorded here and sent.
    public var soundPieces = 0
    public var soundBytes = 0
    public var recordedBytes = 0
    /// What the server has asked of the folders shared with it.
    public var fileRequests = 0
}
