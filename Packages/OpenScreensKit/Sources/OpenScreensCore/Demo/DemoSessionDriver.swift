import Foundation
import RFBProtocol
import RFBTransport

/// Runs a session on the demo computer under the engine's session, which
/// shows it, sends it input and reconnects it as it does any other.
///
/// It opens no connection. What the engine is told is the same as if there
/// were one: the picture as framebuffer rectangles, one update at a time,
/// and the pointer as the shapes a Mac sends.
final class DemoSessionDriver: ForeignSessionDriver, @unchecked Sendable {
    private let machine: DemoMachine
    private let pixelFormat: PixelFormat
    private let lock = NSLock()

    // Guarded by `lock`.
    private var emit: (@Sendable (SessionEvent) -> Void)?
    private var isStopped = false
    private var outstandingUpdates = 0
    private var updates = 0
    private var rectangles = 0
    private var bytes = 0
    private var startedAt: Date?
    /// What to hide the machine with, once it is shown here.
    private var shown: Int?

    /// Whether there may be something new to show.
    private let news: AsyncStream<Void>
    private let tell: AsyncStream<Void>.Continuation
    private var pump: Task<Void, Never>?

    init(machine: DemoMachine, pixelFormat: PixelFormat) {
        self.machine = machine
        self.pixelFormat = pixelFormat
        (news, tell) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    private func locked<T>(_ body: () -> T) -> T { lock.withLock(body) }

    func start(emit: @escaping @Sendable (SessionEvent) -> Void) async throws {
        let mayStart = locked {
            guard !isStopped else { return false }
            self.emit = emit
            startedAt = Date()
            return true
        }
        guard mayStart else {
            // Stopped before it began: `stop` had nobody to tell yet.
            emit(.stateChanged(.disconnected))
            emit(.disconnected)
            throw VNCProtocolError.connectionClosed
        }
        emit(.stateChanged(.connecting))
        let shown = await machine.show { [tell] in tell.yield() }
        let first = await machine.takeUpdate()
        let goesOn = locked {
            self.shown = shown
            return !isStopped
        }
        guard goesOn else {
            // Stopped meanwhile, which has said so already.
            await machine.hide(shown)
            throw VNCProtocolError.connectionClosed
        }
        emit(.stateChanged(.operational))
        emit(.serverInit(ServerInit(
            framebufferWidth: UInt16(clamping: first.size?.width ?? 0),
            framebufferHeight: UInt16(clamping: first.size?.height ?? 0),
            pixelFormat: pixelFormat,
            name: String(localized: "Demo Computer"))))
        send(first, isFirst: true)
        pump = Task { [weak self, news] in
            for await _ in news {
                guard let self else { return }
                guard self.locked({ self.outstandingUpdates == 0 }) else { continue }
                self.send(await self.machine.takeUpdate())
            }
        }
    }

    private func send(_ update: DemoMachine.Update, isFirst: Bool = false) {
        guard let emit = locked({ isStopped ? nil : self.emit }) else { return }
        if let copied = update.copied { emit(.clipboardContent(.text(copied))) }
        var batches: [[(FramebufferRect, Data)]] = []
        if !isFirst, let size = update.size {
            batches.append([(FramebufferRect(
                x: 0, y: 0, width: UInt16(clamping: size.width), height: UInt16(clamping: size.height),
                encoding: .desktopSize), Data())])
        }
        var pieces = update.pieces.map { rect, pixels in
            (rect, RDPSessionDriver.convert(pixels, to: pixelFormat))
        }
        if let pointer = update.pointer { pieces.append(CursorRecord.rect(pointer.shape, id: pointer.id)) }
        if !pieces.isEmpty { batches.append(pieces) }
        locked {
            outstandingUpdates += batches.count
            updates += batches.count
            rectangles += update.pieces.count
            bytes += pieces.reduce(0) { $0 + $1.1.count }
        }
        for batch in batches { emit(.framebufferUpdate(batch)) }
    }

    func updateApplied() async throws {
        locked { outstandingUpdates = max(0, outstandingUpdates - 1) }
        tell.yield()
    }

    // MARK: Input

    func send(_ events: [ClientInputEvent]) async throws {
        for event in events {
            switch event {
            case let .key(isDown, key): await machine.key(key, isDown: isDown)
            case let .physicalKey(isDown, key, _): await machine.key(key, isDown: isDown)
            case let .pointer(buttons, x, y): await machine.pointer(buttons: buttons, x: Int(x), y: Int(y))
            }
        }
    }

    func scroll(_ event: AppleScrollEvent) async throws { await machine.scroll(event) }

    func sendClipboard(_ content: ClipboardContent) async throws {
        if let text = content.plainText { await machine.setClipboard(text) }
    }

    func requestDesktopSize(width: UInt16, height: UInt16, scalePercent: Int?) async throws {
        await machine.resize(
            to: CGSize(width: Int(width), height: Int(height)), scalePercent: scalePercent ?? 100)
    }

    // MARK: State

    var handshake: TransportHandshakeInfo? { .foreign(contentEncryption: .none) }

    var statistics: TransportStatistics? {
        locked {
            guard let startedAt else { return nil }
            return .foreign(
                bytesReceived: UInt64(bytes), updates: UInt64(updates), rectangles: UInt64(rectangles),
                bytesSent: 0, recentBitrateKbps: nil, recentInterval: nil,
                connectionUptime: Date().timeIntervalSince(startedAt))
        }
    }

    func stop() async {
        let (emit, shown) = locked {
            defer {
                isStopped = true
                self.emit = nil
            }
            return (self.emit, self.shown)
        }
        guard let emit else { return }
        tell.finish()
        if let shown { await machine.hide(shown) }
        emit(.stateChanged(.disconnected))
        emit(.disconnected)
    }
}

/// The demo computer of one session, for as long as the session lasts: what
/// is written there is there still when it connects again.
public final class DemoSession: Sendable {
    private let machine = DemoMachine()

    public init() {}

    /// What the engine runs the session with.
    public var factory: ForeignSessionFactory {
        { [machine] context in DemoSessionDriver(machine: machine, pixelFormat: context.pixelFormat) }
    }

    /// Lets it be heard here, and hear what is said here, or not.
    public func use(_ audio: SessionAudio, forSound: Bool, forMicrophone: Bool) {
        Task { [machine] in
            await machine.use(
                player: forSound ? audio.player : nil, microphone: forMicrophone ? audio.microphone : nil)
        }
    }
}
