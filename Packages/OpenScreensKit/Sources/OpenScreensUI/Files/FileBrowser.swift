import Foundation
import Observation
import OpenScreensCore

/// The files of a remote computer, over SFTP.
///
/// One browser is one SSH connection to the computer: it signs in the way a
/// secure tunnel would, lists folders, and copies files and folders in both
/// directions, one transfer at a time. When the connection is lost, the next
/// thing asked of the browser makes it again.
@Observable
public final class FileBrowser: Identifiable {

    public enum Phase: Equatable {
        case connecting
        /// The SSH server wants a name and password.
        case signIn(SignInPrompt)
        /// The SSH server presented a key the user has to vouch for.
        case hostKey(RemoteSession.HostKeyPrompt)
        case ready
        case failed(String)
    }

    public struct SignInPrompt: Equatable {
        /// Why the user is being asked, when an attempt was rejected.
        public var message: String?
        public var username: String
    }

    /// One file or folder on its way to or from the computer.
    public struct Transfer: Identifiable, Equatable {
        public enum State: Equatable {
            case waiting, running, finished, failed(String), cancelled
        }

        public let id = UUID()
        public var name: String
        public var isUpload: Bool
        public var completed: Int64 = 0
        public var total: Int64?
        public var state = State.waiting
        /// How many files and folders a finished transfer left out because
        /// their names cannot be used here.
        public var skippedCount = 0

        public var fraction: Double? {
            guard let total, total > 0 else { return nil }
            return min(1, Double(completed) / Double(total))
        }

        /// Says that the copy is not complete, when it is not.
        public var skippedNote: String? {
            switch skippedCount {
            case ..<1: nil
            case 1: String(localized: "1 item with a name that cannot be shown was skipped.")
            default: String(localized: "\(skippedCount) items with names that cannot be shown were skipped.")
            }
        }

        public var isActive: Bool {
            state == .waiting || state == .running
        }
    }

    public let id = UUID()
    public let computer: Computer

    public private(set) var phase = Phase.connecting
    /// The folder being shown, as the server names it.
    public private(set) var path = ""
    public private(set) var items: [SFTPItem] = []
    /// How many things in the folder are missing from ``items`` because
    /// their names cannot be used: they are not text, or not the name of
    /// one thing. They cannot be opened, copied or deleted from here.
    public private(set) var unlistedCount = 0
    public private(set) var isLoading = false
    public private(set) var transfers: [Transfer] = []
    /// What went wrong with the last thing the user asked for.
    public var errorMessage: String?
    public var showsHiddenFiles = false {
        didSet { applyListing() }
    }

    @ObservationIgnored private let credentials: CredentialStore
    @ObservationIgnored private let sshKeys: SSHKeyStore
    @ObservationIgnored private let knownHosts: KnownHostsStore
    @ObservationIgnored private var client: SSHClient?
    @ObservationIgnored private(set) var sftp: SFTPClient?
    @ObservationIgnored private var listing: [SFTPItem] = []
    @ObservationIgnored private var entered: (username: String, password: String, remember: Bool)?
    @ObservationIgnored private var hostKeyAnswer: CheckedContinuation<Bool, Never>?
    @ObservationIgnored private var connectTask: Task<Void, Never>?
    @ObservationIgnored private var queue: [Job] = []
    @ObservationIgnored private var runner: Task<Void, Never>?
    @ObservationIgnored private var isClosed = false
    /// The folder to show once there is a connection again.
    @ObservationIgnored private var folderToResume: String?
    /// Whether the connection has been good for anything. One that is lost
    /// before it was is not made again by itself, or a server that hangs up
    /// on everyone would be called over and over.
    @ObservationIgnored private var connectionHasWorked = false
    @ObservationIgnored private var lastListed: ContinuousClock.Instant?
    /// How long the folder shown is left as it was listed while more files
    /// are on their way into it.
    @ObservationIgnored var listingInterval = Duration.seconds(2)
    /// Lists the folder once that time is over, where something was copied
    /// into it meanwhile.
    @ObservationIgnored private var laterListing: Task<Void, Never>?
    /// The names of what was copied into the folder shown since it was
    /// listed.
    @ObservationIgnored private var copiedSinceListed: Set<String> = []

    private struct Job {
        let id: Transfer.ID
        let work: Work
        /// Whether it was put back once already, because the connection
        /// turned out to be gone before anything was copied.
        var wasPutBack = false
    }

    private enum Work {
        case upload(local: URL, remoteDirectory: String)
        case download(item: SFTPItem, localDirectory: URL)
    }

    public init(
        computer: Computer,
        credentials: CredentialStore,
        sshKeys: SSHKeyStore,
        knownHosts: KnownHostsStore
    ) {
        self.computer = computer
        self.credentials = credentials
        self.sshKeys = sshKeys
        self.knownHosts = knownHosts
    }

    isolated deinit {
        connectTask?.cancel()
        laterListing?.cancel()
        runner?.cancel()
        hostKeyAnswer?.resume(returning: false)
    }

    // MARK: - Where and who

    /// The SSH server holding the files: the computer itself.
    private var port: Int {
        // A port set for a tunnel to the computer itself is its SSH port.
        computer.ssh.isEnabled && tunnelsToItself ? computer.ssh.port : 22
    }

    private var tunnelsToItself: Bool {
        computer.ssh.host.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private var savedUsername: String {
        let ssh = computer.ssh.username.trimmingCharacters(in: .whitespaces)
        if tunnelsToItself, !ssh.isEmpty { return ssh }
        return computer.username?.trimmingCharacters(in: .whitespaces) ?? ""
    }

    private enum Identity {
        case ready(username: String, credential: SSHCredential)
        case needsSignIn(username: String)
    }

    /// On a Mac, Remote Login is the same account as screen sharing, so the
    /// saved name and password are tried before asking.
    private func identity() -> Identity {
        let username = entered?.username ?? savedUsername
        // A key that cannot be read is passed over like one that is not
        // there, and the user is asked to sign in with a password instead.
        if entered == nil, tunnelsToItself, computer.ssh.authentication == .key,
           let keyID = computer.ssh.keyID, let key = try? sshKeys.privateKey(for: keyID), !username.isEmpty {
            return .ready(username: username, credential: .key(key))
        }
        let password = entered?.password
            ?? (tunnelsToItself ? credentials.password(for: computer.id, kind: .ssh) : nil)
            ?? credentials.password(for: computer.id, kind: .screenSharing)
        guard let password, !password.isEmpty, !username.isEmpty else {
            return .needsSignIn(username: username)
        }
        return .ready(username: username, credential: .password(password))
    }

    // MARK: - Connecting

    public func start() {
        guard connectTask == nil, sftp == nil, !isClosed else { return }
        switch identity() {
        case .needsSignIn(let username):
            phase = .signIn(SignInPrompt(message: nil, username: username))
        case .ready(let username, let credential):
            connect(username: username, credential: credential)
        }
    }

    public func submit(username: String, password: String, remember: Bool) {
        entered = (username.trimmingCharacters(in: .whitespaces), password, remember)
        start()
    }

    public func answerHostKey(trust: Bool) {
        if case .hostKey = phase { phase = .connecting }
        hostKeyAnswer?.resume(returning: trust)
        hostKeyAnswer = nil
    }

    private func connect(username: String, credential: SSHCredential) {
        phase = .connecting
        let host = computer.host
        let port = port
        connectTask = Task { [weak self, knownHosts] in
            do {
                let client = try await SSHClient.connect(
                    host: host, port: port, username: username, credential: credential,
                    knownHosts: knownHosts,
                    hostKeyPolicy: { [weak self] challenge in
                        await self?.decide(challenge) ?? false
                    })
                let sftp = try await client.openSFTP()
                let home = try await sftp.homeDirectory()
                guard let self, !self.isClosed else {
                    await client.close()
                    return
                }
                self.client = client
                self.sftp = sftp
                // Done before the folder is read: should the connection be
                // lost again on that, another one can be made.
                self.connectTask = nil
                self.connectionHasWorked = false
                self.rememberSignInIfAsked()
                self.phase = .ready
                let folder = self.folderToResume ?? home
                self.folderToResume = nil
                if await !self.load(folder), folder != home {
                    await self.load(home)
                }
                self.runNext()
            } catch {
                self?.connectTask = nil
                if error is CancellationError { return }
                self?.connectionFailed(error)
            }
        }
    }

    /// Makes a new connection in place of `lost`, if that is what `error`
    /// says has happened to it, and goes on where the old one stopped: with
    /// the folder that was shown and the transfers that are waiting.
    ///
    /// - Parameter folder: The folder to show, when it is another one that
    ///   was asked for.
    /// - Returns: Whether the connection was lost.
    @discardableResult
    private func reconnect(
        inPlaceOf lost: SFTPClient, after error: any Error, toShow folder: String? = nil
    ) -> Bool {
        switch error {
        case SFTPError.connectionClosed, SFTPError.connectionFailed, SSHError.closed: break
        default: return false
        }
        guard !isClosed else { return true }
        guard sftp === lost else {
            // Something else came across it first.
            if sftp == nil, let folder { folderToResume = folder }
            return true
        }
        let client = client
        self.client = nil
        sftp = nil
        Task { await client?.close() }
        folderToResume = folder ?? (path.isEmpty ? nil : path)
        if connectionHasWorked {
            start()
        } else {
            phase = .failed(error.localizedDescription)
        }
        return true
    }

    private func decide(_ challenge: SSHHostKeyChallenge) async -> Bool {
        let expected: String?
        switch challenge.verdict {
        case .trusted: return true
        case .unknown: expected = nil
        case .mismatch(let onRecord, _): expected = onRecord
        // Without the record a changed key would look like a new server.
        case .storeUnreadable: return false
        }
        guard !isClosed else { return false }
        let accepted = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                hostKeyAnswer?.resume(returning: false)
                hostKeyAnswer = continuation
                phase = .hostKey(RemoteSession.HostKeyPrompt(
                    host: challenge.host, port: challenge.port,
                    keyType: challenge.keyType, fingerprint: challenge.fingerprint,
                    expectedFingerprint: expected))
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.answerHostKey(trust: false)
            }
        }
        guard accepted else { return false }
        do {
            // Not recorded if the record changed while the user was deciding:
            // what they agreed to is then no longer the question.
            return try challenge.trust() == .trusted
        } catch {
            // It could not be saved, so the user is asked again next time.
            return true
        }
    }

    private func connectionFailed(_ error: any Error) {
        if let error = error as? SSHError {
            switch error {
            case .authenticationFailed:
                let username = entered?.username ?? savedUsername
                entered = nil
                phase = .signIn(SignInPrompt(
                    message: String(localized: "The computer did not accept that user name and password for Remote Login."),
                    username: username))
                return
            case .hostKeyRejected:
                phase = .failed(String(localized: "The connection was stopped because the computer's SSH key was not trusted."))
                return
            case .knownHostsUnreadable:
                phase = .failed(RemoteSession.sentences(error.localizedDescription, RemoteSession.trustedServersAdvice))
                return
            // A refusal is told by the handshake in the user's language, or
            // by the system as "Connection refused", which is always English.
            case .connectionFailed(let detail)
                where detail == SSHError.refusal(port: port) || detail.localizedCaseInsensitiveContains("refused"):
                phase = .failed(computer.kind.isApple
                    ? String(localized: "The computer refused the connection. Turn on Remote Login in System Settings › General › Sharing on that Mac to browse its files.")
                    : String(localized: "The computer refused the connection. Browsing files needs an SSH server running on it."))
                return
            default:
                break
            }
        }
        phase = .failed(error.localizedDescription)
    }

    private func rememberSignInIfAsked() {
        guard let entered, entered.remember,
              credentials.password(for: computer.id, kind: .screenSharing) != entered.password else { return }
        try? credentials.setPassword(entered.password, for: computer.id, kind: .ssh)
    }

    /// How long the connection is kept after the window is closed, for the
    /// computer to take the partial files of a copy away.
    private static let tidyingLimit = Duration.seconds(2)

    /// Ends the connection. Transfers still under way are stopped.
    ///
    /// - Returns: What is left to do before the connection goes, when
    ///   something was being copied: its partial files are to be taken away.
    ///   That is over soon and happens by itself, unless the app is gone
    ///   before it is.
    @discardableResult
    public func close() -> Task<Void, Never>? {
        guard !isClosed else { return nil }
        isClosed = true
        answerHostKey(trust: false)
        connectTask?.cancel()
        laterListing?.cancel()
        runner?.cancel()
        queue.removeAll()
        for index in transfers.indices where transfers[index].isActive {
            transfers[index].state = .cancelled
        }
        let (client, sftp, runner) = (client, sftp, runner)
        self.client = nil
        self.sftp = nil
        guard let client else { return nil }
        guard let sftp, let runner else {
            Task { await client.close() }
            return nil
        }
        return Task {
            // It goes after this long in any case, and with it whatever is
            // waited for here.
            let limit = Task {
                try await Task.sleep(for: Self.tidyingLimit)
                await client.close()
            }
            // A copy that is cancelled asks for its partial files to be
            // removed, and does not wait to hear of it.
            await runner.value
            await sftp.finishDiscarding()
            limit.cancel()
            await client.close()
        }
    }

    // MARK: - Folders

    /// The folder above the one shown, or `nil` at the top.
    public var parentPath: String? {
        guard path != "/", !path.isEmpty else { return nil }
        let trimmed = path.hasSuffix("/") ? String(path.dropLast()) : path
        guard let slash = trimmed.lastIndex(of: "/") else { return nil }
        let parent = String(trimmed[..<slash])
        return parent.isEmpty ? "/" : parent
    }

    /// The name of the folder shown.
    public var folderName: String {
        if path == "/" || path.isEmpty { return "/" }
        return path.split(separator: "/").last.map(String.init) ?? path
    }

    public func open(_ item: SFTPItem) {
        guard let sftp else { return }
        if item.isDirectory {
            Task { await load(item.path) }
        } else if item.isSymlink {
            // A link to a folder opens like one.
            Task {
                do {
                    let target = try await sftp.attributes(of: item.path, followSymlinks: true)
                    if target.isDirectory { await load(item.path) }
                } catch {
                    // One that leads nowhere just does not open.
                    reconnect(inPlaceOf: sftp, after: error)
                }
            }
        }
    }

    public func goUp() {
        guard let parentPath else { return }
        Task { await load(parentPath) }
    }

    public func refresh() {
        Task { await load(path) }
    }

    public func go(to path: String) {
        Task { await load(path) }
    }

    /// - Returns: Whether the folder is shown, or will be once there is a
    ///   connection again.
    @discardableResult
    private func load(_ newPath: String) async -> Bool {
        guard let sftp else { return false }
        isLoading = true
        defer { isLoading = false }
        do {
            let resolved = try await sftp.realPath(newPath)
            let listed = try await sftp.listing(of: resolved)
            path = resolved
            listing = listed.items
            unlistedCount = listed.unusableNameCount
            connectionHasWorked = true
            lastListed = .now
            copiedSinceListed = []
            laterListing?.cancel()
            laterListing = nil
            applyListing()
            return true
        } catch {
            if reconnect(inPlaceOf: sftp, after: error, toShow: newPath) { return true }
            report(error) { String(localized: "Couldn't open that folder: \($0)") }
            return false
        }
    }

    private func applyListing() {
        items = listing
            .filter { $0.name != "." && $0.name != ".." }
            .filter { showsHiddenFiles || !$0.name.hasPrefix(".") }
            .sorted { a, b in
                if a.isDirectory != b.isDirectory { return a.isDirectory }
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
    }

    /// Says that the folder holds more than is shown, when it does.
    public var unlistedNote: String? {
        Self.unlistedNote(for: unlistedCount)
    }

    static func unlistedNote(for count: Int) -> String? {
        switch count {
        case ..<1: nil
        case 1: String(localized: "1 item with a name that cannot be shown is not listed.")
        default: String(localized: "\(count) items with names that cannot be shown are not listed.")
        }
    }

    /// Says what could not be done and why.
    ///
    /// - Parameter message: The whole sentence, given the reason. What was
    ///   being done is part of it and not put into it, so that it can be
    ///   said in another language.
    private func report(_ error: any Error, message: (String) -> String) {
        if error is CancellationError { return }
        errorMessage = message(error.localizedDescription)
    }

    static func join(_ directory: String, _ name: String) -> String {
        directory.hasSuffix("/") ? directory + name : directory + "/" + name
    }

    /// A name can be used as it is: not empty, not a path. The rule is the
    /// one listings and downloads go by.
    static func isUsableName(_ name: String) -> Bool {
        SFTPPath.isUsableName(name)
    }

    // MARK: - Changes

    public func makeFolder(named name: String) {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard let sftp, Self.isUsableName(name) else { return }
        let target = Self.join(path, name)
        Task {
            do {
                try await sftp.makeDirectory(target)
                await load(path)
            } catch {
                report(error) { String(localized: "Couldn't create the folder: \($0)") }
                reconnect(inPlaceOf: sftp, after: error)
            }
        }
    }

    public func rename(_ item: SFTPItem, to name: String) {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard let sftp, Self.isUsableName(name), name != item.name else { return }
        guard !listing.contains(where: { $0.name == name }) else {
            errorMessage = String(localized: "There is already something called “\(name)” here.")
            return
        }
        let target = Self.join(path, name)
        Task {
            do {
                try await sftp.rename(item.path, to: target)
                await load(path)
            } catch {
                report(error) { String(localized: "Couldn't rename “\(item.name)”: \($0)") }
                reconnect(inPlaceOf: sftp, after: error)
            }
        }
    }

    /// Deletes files and folders, folders with everything in them.
    public func delete(_ doomed: [SFTPItem]) {
        guard let sftp, !doomed.isEmpty else { return }
        Task {
            do {
                for item in doomed {
                    try await Self.remove(item, using: sftp)
                }
            } catch {
                report(error) { String(localized: "Couldn't delete everything selected: \($0)") }
            }
            await load(path)
        }
    }

    private static func remove(_ item: SFTPItem, using sftp: SFTPClient) async throws {
        // A link is removed as a link, whatever it points to.
        guard item.isDirectory else {
            try await sftp.remove(item.path)
            return
        }
        let contents = try await sftp.listing(of: item.path)
        for child in contents.items where child.name != "." && child.name != ".." {
            try Task.checkCancellation()
            try await remove(child, using: sftp)
        }
        // What cannot be named cannot be deleted, and the folder is not
        // empty without it. Say so, in place of the server's "failure".
        guard contents.unusableNameCount == 0 else {
            throw UndeletableContents(folder: item.name)
        }
        try await sftp.removeDirectory(item.path)
    }

    private struct UndeletableContents: LocalizedError {
        let folder: String

        var errorDescription: String? {
            String(localized: "“\(folder)” holds items with names that cannot be shown, which can only be deleted on the computer itself.")
        }
    }

    // MARK: - Transfers

    /// Names among `urls` that already exist in the folder shown, those that
    /// were copied there since it was listed included.
    public func conflicts(for urls: [URL]) -> [String] {
        let existing = copiedSinceListed.union(listing.map(\.name))
        return urls.map(\.lastPathComponent).filter(existing.contains)
    }

    /// Copies files and folders from this device into the folder shown.
    public func upload(_ urls: [URL]) {
        guard sftp != nil else { return }
        for url in urls {
            enqueue(
                Transfer(name: url.lastPathComponent, isUpload: true),
                .upload(local: url, remoteDirectory: path))
        }
    }

    /// Copies files and folders from the computer into a folder here.
    public func download(_ wanted: [SFTPItem], to directory: URL) {
        guard sftp != nil else { return }
        for item in wanted {
            enqueue(
                Transfer(name: item.name, isUpload: false, total: item.isDirectory ? nil : item.size),
                .download(item: item, localDirectory: directory))
        }
    }

    public func cancel(_ id: Transfer.ID) {
        if let waiting = queue.firstIndex(where: { $0.id == id }) {
            queue.remove(at: waiting)
            update(id) { $0.state = .cancelled }
        } else if transfers.first(where: { $0.id == id })?.state == .running {
            runner?.cancel()
        }
    }

    /// The transfers to show where there is not room for all of them: the one
    /// under way, then those that failed, the ones up next, and what was
    /// copied last. They stay in the order they were asked for.
    static func mostTelling(of transfers: [Transfer], limit: Int) -> [Transfer] {
        guard transfers.count > limit else { return transfers }
        func rank(_ index: Int) -> (kind: Int, place: Int) {
            switch transfers[index].state {
            case .running: (0, index)
            case .failed: (1, -index)
            case .waiting: (2, index)
            case .finished, .cancelled: (3, -index)
            }
        }
        return transfers.indices
            .sorted { rank($0) < rank($1) }
            .prefix(limit)
            .sorted()
            .map { transfers[$0] }
    }

    public func clearFinishedTransfers() {
        transfers.removeAll { !$0.isActive }
    }

    private func enqueue(_ transfer: Transfer, _ work: Work) {
        transfers.append(transfer)
        queue.append(Job(id: transfer.id, work: work))
        runNext()
    }

    private func update(_ id: Transfer.ID, _ change: (inout Transfer) -> Void) {
        guard let index = transfers.firstIndex(where: { $0.id == id }) else { return }
        change(&transfers[index])
    }

    private func runNext() {
        guard runner == nil, !queue.isEmpty, let sftp, !isClosed else { return }
        let job = queue.removeFirst()
        let id = job.id
        update(id) { $0.state = .running }
        runner = Task { [weak self] in
            if !job.wasPutBack, let loss = await sftp.ending, let self, !Task.isCancelled {
                // The connection went while there was nothing to do on it.
                // None of this has been copied yet, so it can wait for the
                // next one.
                self.queue.insert(Job(id: id, work: job.work, wasPutBack: true), at: 0)
                self.update(id) { $0.state = .waiting }
                self.runner = nil
                self.reconnect(inPlaceOf: sftp, after: loss)
                return
            }
            let progress: SFTPProgressHandler = { [weak self] completed, total in
                Task { @MainActor [weak self] in
                    self?.update(id) {
                        $0.completed = max($0.completed, completed)
                        if let total { $0.total = total }
                    }
                }
            }
            var outcome = Transfer.State.finished
            var skipped = 0
            var failure: (any Error)?
            do {
                skipped = try await Self.perform(job.work, using: sftp, progress: progress)
            } catch is CancellationError {
                outcome = .cancelled
            } catch {
                outcome = Task.isCancelled ? .cancelled : .failed(error.localizedDescription)
                failure = error
            }
            guard let self else { return }
            self.update(id) {
                $0.state = outcome
                $0.skippedCount = skipped
            }
            self.runner = nil
            if let failure, self.reconnect(inPlaceOf: sftp, after: failure) {
                // Those still waiting go on once there is a connection.
                return
            }
            if case .upload(let local, let directory) = job.work, directory == self.path {
                if self.isListingDue {
                    // In a task of its own: this one is cancelled if the copy
                    // was, and what was copied before it may still have to be
                    // shown.
                    _ = await Task { await self.load(self.path) }.value
                } else {
                    if outcome == .finished { self.copiedSinceListed.insert(local.lastPathComponent) }
                    self.listLater()
                }
            }
            self.runNext()
        }
    }

    /// Whether what was just copied into the folder shown is to be shown now.
    /// That waits a little while the next copy goes there too: listing the
    /// folder takes about as long as copying a small file, and longer the
    /// more there is in it.
    private var isListingDue: Bool {
        guard case .upload(_, path)? = queue.first?.work, let lastListed else { return true }
        return lastListed.duration(to: .now) >= listingInterval
    }

    /// Lists the folder shown when the time for it has come. The next copy
    /// may be of a large file, and is not waited for.
    private func listLater() {
        guard laterListing == nil, let lastListed else { return }
        let due = lastListed + listingInterval
        laterListing = Task { [weak self] in
            try? await Task.sleep(until: due, clock: .continuous)
            guard !Task.isCancelled, let self else { return }
            laterListing = nil
            await load(path)
        }
    }

    /// - Returns: How many files and folders were left out because their
    ///   names cannot be used here.
    private static func perform(
        _ work: Work, using sftp: SFTPClient, progress: @escaping SFTPProgressHandler
    ) async throws -> Int {
        switch work {
        case .upload(let local, let remoteDirectory):
            // A file picked or dropped comes with access that has to be
            // claimed for as long as it is being read, and before asking
            // whether it is a folder.
            let scoped = local.startAccessingSecurityScopedResource()
            defer { if scoped { local.stopAccessingSecurityScopedResource() } }
            let isDirectory = (try? local.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            let target = join(remoteDirectory, local.lastPathComponent)
            if isDirectory {
                try await sftp.uploadDirectory(localURL: local, to: target, progress: progress)
            } else {
                try await sftp.upload(localURL: local, to: target, progress: progress)
            }
            return 0
        case .download(let item, let localDirectory):
            let scoped = localDirectory.startAccessingSecurityScopedResource()
            defer { if scoped { localDirectory.stopAccessingSecurityScopedResource() } }
            let target = unusedURL(for: item.name, in: localDirectory)
            guard item.isDirectory else {
                try await sftp.download(remotePath: item.path, to: target, progress: progress)
                return 0
            }
            return try await sftp.downloadDirectory(
                remotePath: item.path, to: target, progress: progress).unusableNameCount
        }
    }

    /// Where to put a download so that it replaces nothing: `name`, or
    /// `name 2`, `name 3`… when that is taken. A remote name is not trusted
    /// to be a plain file name.
    static func unusedURL(for name: String, in directory: URL) -> URL {
        // Slashes and NULs are replaced one code point at a time. Searching
        // the text for "/" would step over a slash that has a combining mark
        // after it, and leave it in the name.
        var safe = String.UnicodeScalarView()
        for scalar in name.unicodeScalars where scalar != "\0" {
            safe.append(scalar == "/" ? "_" : scalar)
        }
        // Whatever is left has to lead into the folder and nowhere else.
        let plain = SFTPPath.localURL(for: String(safe), in: directory) == nil ? "Download" : String(safe)
        let base = (plain as NSString).deletingPathExtension
        let ext = (plain as NSString).pathExtension
        var candidate = directory.appending(path: plain)
        var number = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            let numbered = ext.isEmpty ? "\(base) \(number)" : "\(base) \(number).\(ext)"
            candidate = directory.appending(path: numbered)
            number += 1
        }
        return candidate
    }
}
