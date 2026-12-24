import Foundation
import RDP

/// What of this device a Remote Desktop session may use: its loudspeakers and
/// its microphone, and the folders the user shares with the computer.
///
/// It belongs to the session and outlives its connections. What is changed
/// here is so for the connection there is, and for the next.
public final class RDPSessionDevices: Sendable {
    public let audio: SessionAudio
    private let sharing: FolderSharing

    /// The folders that are not shared after all, and why, whenever that
    /// changes.
    public let folderProblems: AsyncStream<[SharedFolder.ID: SharedFolderProblem]>

    public init(audio: SessionAudio = SessionAudio()) {
        self.audio = audio
        let (problems, continuation) = AsyncStream.makeStream(
            of: [SharedFolder.ID: SharedFolderProblem].self, bufferingPolicy: .bufferingNewest(1))
        folderProblems = problems
        sharing = FolderSharing { continuation.yield($0) }
    }

    /// Shares these folders and no others.
    public func share(_ folders: [SharedFolder]) {
        // In the order they are asked for, whichever comes to run first.
        let turn = sharing.turns.next()
        Task { await sharing.share(folders, turn: turn) }
    }

    /// Has a client share them from now on, in place of the one before.
    func use(_ client: RDPClient) async { await sharing.use(client) }

    func notShared(_ folder: RDPFolder, _ problem: RDPFolderProblem) async {
        await sharing.notShared(folder, problem == .refused ? .refused : .notFound)
    }
}

/// Why a folder is not shared.
public enum SharedFolderProblem: Sendable {
    /// It is not there any more, or this app may not open it.
    case notFound
    /// The computer does not take it. It may be set not to take any.
    case refused
}

/// Opens the folders, and keeps the client told of them.
private actor FolderSharing {
    /// A folder this app may use for as long as this is kept.
    private final class Access {
        let folder: RDPFolder
        private let url: URL
        private let isAccessing: Bool

        init?(_ shared: SharedFolder) {
            guard let url = shared.locate() else { return nil }
            self.url = url
            isAccessing = url.startAccessingSecurityScopedResource()
            folder = RDPFolder(name: shared.name, path: url.path(percentEncoded: false), isReadOnly: shared.isReadOnly)
        }

        deinit { if isAccessing { url.stopAccessingSecurityScopedResource() } }
    }

    private var wanted: [SharedFolder] = []
    private var open: [(folder: SharedFolder, access: Access)] = []
    private weak var client: RDPClient?
    private var problems: [SharedFolder.ID: SharedFolderProblem] = [:] {
        didSet { if problems != oldValue { onProblems(problems) } }
    }
    private let onProblems: @Sendable ([SharedFolder.ID: SharedFolderProblem]) -> Void

    nonisolated let turns = Turns()
    private var lastTurn = 0

    /// Numbers that go up, for what is not to overtake what came before.
    final class Turns: @unchecked Sendable {
        private let lock = NSLock()
        private var last = 0
        func next() -> Int {
            lock.withLock {
                last += 1
                return last
            }
        }
    }

    init(onProblems: @escaping @Sendable ([SharedFolder.ID: SharedFolderProblem]) -> Void) {
        self.onProblems = onProblems
    }

    func share(_ folders: [SharedFolder], turn: Int) async {
        guard turn > lastTurn else { return }
        lastTurn = turn
        wanted = folders
        await tell()
    }

    /// A new connection. What was not there for the last may be by now: a
    /// disk that has been connected since.
    func use(_ client: RDPClient) async {
        self.client = client
        problems = [:]
        await tell()
    }

    private func tell() async {
        let before = open
        var problems = problems.filter { id, _ in wanted.contains { $0.id == id } }
        open = wanted.compactMap { folder in
            if let known = before.first(where: { $0.folder == folder }) { return known }
            let access = Access(folder)
            problems[folder.id] = access == nil ? .notFound : nil
            return access.map { (folder, $0) }
        }
        self.problems = problems
        await client?.share(open.map(\.access.folder))
        // Those that are gone are let go of once the client has.
        withExtendedLifetime(before) {}
    }

    func notShared(_ folder: RDPFolder, _ problem: SharedFolderProblem) {
        for (shared, access) in open where access.folder == folder { problems[shared.id] = problem }
    }
}
