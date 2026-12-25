import Foundation
import Observation
import OpenScreensCore
#if os(macOS)
import AppKit
#endif

/// The app's shared state: the library, preferences, credentials and every
/// open session. One instance is created at launch and placed in the
/// environment.
@Observable
public final class AppModel {
    public let library: LibraryStore
    public let settings: AppSettings
    public let credentials: CredentialStore
    public let sessions: SessionManager

    /// Computers advertising screen sharing on the local network.
    public let nearby: NearbyBrowser
    /// Devices in the user's tailnet.
    public let tailscale: TailscaleDirectory
    /// Keeps the library the same on the user's devices through iCloud.
    public let sync: CloudSyncEngine
    public let sshKeys: SSHKeyStore
    public let knownHosts: KnownHostsStore
    /// Screen sharing servers trusted by the certificate or the key they
    /// present.
    public let trustedServers: KnownHostsStore
    /// Last-seen pictures of the computers in the library.
    public let previews: PreviewStore
    /// The folders of this device that each computer may use.
    public let sharedFolders: SharedFolderStore
    /// The optional lock in front of everything, shared by every window.
    public let lock: AppLock
    /// Where an update to the app stands. The Mac app gives it something to
    /// update with; on iPhone and iPad it only ever says there is nothing.
    public let updates = UpdateModel()
    /// The releases whose notes have not been shown yet, when the app was
    /// updated since it last ran. Empty the rest of the time.
    public private(set) var whatsNew: [ChangeLog.Entry] = []
    /// The app's asking for a star, and for the people who use it to follow
    /// who makes it.
    public let support: SupportModel

    /// Fixed lists shown instead of what is really out there, so previews
    /// and screenshots do not show anyone's actual network.
    public var sampleDiscovery: SampleDiscovery?

    /// Those of the Files windows that are open.
    @ObservationIgnored private let fileBrowsers = NSHashTable<FileBrowser>.weakObjects()

    @ObservationIgnored private var settingsTask: Task<Void, Never>?
    #if os(macOS)
    /// Finds and installs updates, and tells ``updates`` where they stand.
    @ObservationIgnored private var updater: SparkleUpdater?
    /// Optional localhost-only MCP server for reaching the library from other
    /// local tools. Off by default.
    public let mcpServer: LocalMCPServer
    @ObservationIgnored private let mcpIsIsolated: Bool
    #endif

    /// Whether the library can be seen. It lists the devices in the user's
    /// tailnet, and they are not asked for every minute while nobody looks:
    /// on the Mac that starts Tailscale's own tool each time.
    @ObservationIgnored var isLibraryVisible = true {
        didSet {
            if isLibraryVisible != oldValue { applyDiscoverySettings() }
        }
    }

    /// A link waiting to be opened. The library takes it in; on the Mac the
    /// app's scenes see to one that finds the library's window closed.
    public internal(set) var pendingLink: AppLink?

    /// The model used by the running app. App Intents and the app's scenes
    /// have to agree on one instance.
    public static let shared = AppModel()

    public init(
        library: LibraryStore? = nil,
        settings: AppSettings? = nil,
        credentials: CredentialStore? = nil,
        tailscale: TailscaleDirectory? = nil
    ) {
        let library = library ?? LibraryStore()
        let settings = settings ?? AppSettings()
        // An isolated run keeps its secrets in memory so it never reads from
        // or writes to the user's keychain, and stays out of iCloud.
        let isIsolated = StorageLocation.isIsolated || credentials != nil
        let secrets: any SecretStorage = isIsolated ? InMemorySecretStorage() : KeychainStorage()
        let credentials = credentials ?? CredentialStore(storage: secrets)
        let knownHosts = isIsolated && !StorageLocation.isIsolated
            ? KnownHostsStore(fileURL: nil)
            : KnownHostsStore()
        let trustedServers = isIsolated && !StorageLocation.isIsolated
            ? KnownHostsStore.screenSharingServers(fileURL: nil)
            : KnownHostsStore.screenSharingServers()
        // Keys go in the same keychain as the passwords, under the stricter
        // setting the key store asks for.
        let sshKeys = isIsolated ? SSHKeyStore(storage: secrets) : SSHKeyStore()
        // A model that was handed its own stores keeps its pictures of
        // screens off the disk as well. The tests open sessions by the
        // hundred, on the machines of people who use the app, and a preview
        // of each has no business among theirs.
        let previews = isIsolated && !StorageLocation.isIsolated
            ? PreviewStore(directory: nil)
            : PreviewStore.shared
        let sharedFolders = isIsolated && !StorageLocation.isIsolated
            ? SharedFolderStore(fileURL: nil)
            : SharedFolderStore()
        self.library = library
        self.settings = settings
        self.credentials = credentials
        self.sshKeys = sshKeys
        self.knownHosts = knownHosts
        self.trustedServers = trustedServers
        self.previews = previews
        self.sharedFolders = sharedFolders
        self.lock = AppLock(startsUnlocked: !settings.requiresAuthentication)
        self.sessions = SessionManager(
            library: library, credentials: credentials, settings: settings,
            sshKeys: sshKeys, knownHosts: knownHosts, trustedServers: trustedServers,
            previews: previews, sharedFolders: sharedFolders)
        self.nearby = NearbyBrowser()
        self.tailscale = tailscale ?? TailscaleDirectory(credentials: credentials) { [settings] in
            settings.tailscaleEnabled ? .automatic(tailnet: settings.tailnet) : .off
        }
        self.sync = CloudSyncEngine(
            library: library,
            store: isIsolated ? nil : UbiquitousKeyValueCloudStore())
        #if os(macOS)
        var deliverLink: (@MainActor (AppLink) -> Void)?
        var checkLocked: (@MainActor () -> Bool)?
        let mcpHandler = LibraryMCPHandler(
            library: library,
            settings: settings,
            hasPassword: { credentials.mayHavePassword(for: $0) },
            isLocked: { checkLocked?() ?? true },
            openLink: { deliverLink?($0) })
        self.mcpServer = LocalMCPServer(handler: mcpHandler)
        self.mcpIsIsolated = isIsolated
        #endif
        let support = SupportModel(settings: settings, isQuiet: isIsolated || Self.isDemonstration)
        self.support = support
        sessions.sessionCountsAsUse = { [support] duration in
            support.sessionUsed(connectedFor: duration)
        }
        library.onChange = { [sync] document in
            sync.libraryDidChange(document)
        }
        library.onRemoval = { [previews, sharedFolders] ids in
            for id in ids { previews.remove(for: id) }
            sharedFolders.removeAll(for: ids)
        }
        sync.isEnabled = settings.syncsWithICloud
        library.writeAutomaticBackupIfNeeded()
        #if os(macOS)
        checkLocked = { [weak self] in self?.isLocked ?? true }
        deliverLink = { [weak self] in self?.deliver($0) }
        applyMCPServerSettings()
        #endif
        followSettings()
        updates.isBusy = { [sessions] in
            sessions.sessions.contains { $0.isConnected }
        }
        #if os(macOS)
        updater = SparkleUpdater(model: updates, isIsolated: isIsolated)
        #endif
    }

    // MARK: - Links

    /// Opens what was asked for from outside the app's own windows, by a
    /// Shortcut or over MCP, whichever of the windows are open.
    public func deliver(_ link: AppLink) {
        pendingLink = link
        #if os(macOS)
        NSApplication.shared.activate()
        if isLocked { Task { await lock.unlock() } }
        #endif
    }

    // MARK: - Files

    /// A browser of the computer's files, for a window to show and close.
    func fileBrowser(for computer: Computer) -> FileBrowser {
        let browser = FileBrowser(
            computer: computer, credentials: credentials, sshKeys: sshKeys, knownHosts: knownHosts)
        fileBrowsers.add(browser)
        return browser
    }

    /// Ends what the Files windows are copying, as the app quits: their
    /// windows are not told of that.
    /// - Returns: What is left to do for it. See ``FileBrowser/close()``.
    func closeFileBrowsers() -> [Task<Void, Never>] {
        fileBrowsers.allObjects.compactMap { $0.close() }
    }

    // MARK: - Releases

    /// The change log that came with this build.
    static let bundledChangeLog: ChangeLog = {
        guard let url = Bundle.module.url(forResource: "CHANGELOG", withExtension: "md"),
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            return ChangeLog(markdown: "")
        }
        return ChangeLog(markdown: text)
    }()

    /// A run that was told what to show or where to connect is a test or a
    /// demonstration, as one with its own data folder is.
    static var isDemonstration: Bool {
        #if os(macOS) || DEBUG
        let environment = ProcessInfo.processInfo.environment
        return environment["OPENSCREENS_SAMPLE_DATA"] != nil || environment["OPENSCREENS_CONNECT"] != nil
        #else
        return false
        #endif
    }

    /// Finds out whether the app was updated since it last ran, and if so
    /// which releases there are notes to show for.
    public func prepareWhatsNew() {
        #if DEBUG
        // Lets a scripted launch show what is new in this version, for a
        // picture of it: once, however often the library comes back.
        if !hasShownWhatsNewOnRequest,
           ProcessInfo.processInfo.environment["OPENSCREENS_WHATS_NEW"] != nil,
           let latest = Self.bundledChangeLog.entries.first {
            hasShownWhatsNewOnRequest = true
            whatsNew = [latest]
            return
        }
        #endif
        guard whatsNew.isEmpty, !StorageLocation.isIsolated, !Self.isDemonstration,
              let current = AppVersion.current else { return }
        let entries = WhatsNew.entries(
            in: Self.bundledChangeLog, current: current,
            lastSeen: settings.lastSeenVersion.flatMap(AppVersion.init),
            hasBeenUsed: !library.computers.isEmpty)
        if entries.isEmpty {
            // Nothing to show now. Noting the version is what lets the next
            // one be told apart from it.
            if settings.lastSeenVersion != current.description {
                settings.lastSeenVersion = current.description
            }
        } else {
            whatsNew = entries
            // What is new asks for a star as well, and once in a run of the
            // app is enough.
            support.hasAskedThisRun = true
        }
    }

    #if DEBUG
    @ObservationIgnored private var hasShownWhatsNewOnRequest = false
    #endif

    /// The notes have been read.
    public func dismissWhatsNew() {
        whatsNew = []
        if let current = AppVersion.current {
            settings.lastSeenVersion = current.description
        }
    }

    isolated deinit {
        settingsTask?.cancel()
    }

    // MARK: - Discovery and sync

    /// Starts what the app does while it is in use: looking for computers
    /// and catching up with iCloud. Safe to call again.
    public func becomeActive() {
        applyDiscoverySettings()
        // The disk may have room again, or the phone may have been unlocked
        // for the first time since it was restarted.
        if library.problem != nil { library.saveNow() }
        // An app that is never quit has its days as well.
        library.writeAutomaticBackupIfNeeded()
        sync.syncNow()
    }

    /// Stops looking and writes out anything unsaved, for when the app
    /// leaves the screen.
    public func resignActive() {
        nearby.stop()
        tailscale.stop()
        library.saveNow()
        // A session that is left open has been used as much as one that was
        // closed, and may never be closed: the phone goes into a pocket and
        // the Mac's app is quit.
        sessions.noteUse()
        #if os(macOS)
        mcpServer.stop()
        #endif
    }

    #if os(macOS)
    private func applyMCPServerSettings() {
        guard !mcpIsIsolated else { return }
        if settings.mcpServerEnabled {
            let port = UInt16(AppSettings.clampedMCPPort(settings.mcpServerPort))
            if mcpServer.listeningPort != port {
                mcpServer.start(port: port)
            }
        } else {
            mcpServer.stop()
        }
    }
    #endif

    private func applyDiscoverySettings() {
        // Sample data stands in for the network.
        guard sampleDiscovery == nil else { return }
        if settings.showsNearbyComputers {
            nearby.start()
        } else {
            nearby.stop()
        }
        if settings.tailscaleEnabled, isLibraryVisible {
            tailscale.startAutoRefresh()
        } else {
            tailscale.stop()
        }
    }

    /// Applies preference changes that switch a service on or off.
    private func followSettings() {
        // What the model was built with, and is in effect already.
        settingsTask = Task { [weak self, settings, built = WatchedSettings(settings)] in
            var current = built
            await observeValues {
                WatchedSettings(settings)
            } handle: { value in
                guard let self else { return false }
                guard value != current else { return true }
                current = value
                self.sync.isEnabled = value.sync
                self.applyDiscoverySettings()
                #if os(macOS)
                self.applyMCPServerSettings()
                #endif
                if value.tailscale {
                    // Not waited for: Tailscale may take many seconds to
                    // answer, and the next change is not to wait for that.
                    Task { [tailscale = self.tailscale] in await tailscale.refresh() }
                }
                return true
            }
        }
    }

    private struct WatchedSettings: Equatable {
        var nearby: Bool
        var tailscale: Bool
        var tailnet: String
        var sync: Bool
        var mcpEnabled: Bool
        var mcpPort: Int

        init(_ settings: AppSettings) {
            nearby = settings.showsNearbyComputers
            tailscale = settings.tailscaleEnabled
            tailnet = settings.tailnet
            sync = settings.syncsWithICloud
            mcpEnabled = settings.mcpServerEnabled
            mcpPort = settings.mcpServerPort
        }
    }

    /// A model with sample data that touches neither disk nor keychain.
    public static func preview() -> AppModel {
        let suite = "OpenScreensPreview"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        defaults.removePersistentDomain(forName: suite)
        let library = LibraryStore(fileURL: nil, backupsDirectory: nil)
        let studio = library.add(Computer(
            name: "Studio", host: "studio.local", username: "me", kind: .mac, isFavorite: true))
        library.add(Computer(name: "Mini Server", host: "100.101.102.103", username: "admin", kind: .mac))
        library.add(Computer(
            name: "Workstation", host: "192.168.1.40", port: 3389, kind: .windows, remoteProtocol: .rdp))
        library.add(Computer(name: "Pi", host: "raspberrypi.local", kind: .raspberryPi))
        library.markConnected(studio.id)
        return AppModel(
            library: library,
            settings: AppSettings(defaults: defaults),
            credentials: CredentialStore(storage: InMemorySecretStorage()))
    }

    // MARK: - Library actions that involve more than the store

    /// Removes computers along with their saved passwords and previews.
    public func delete(_ ids: Set<Computer.ID>) {
        for id in ids {
            // A session saves a picture of the screen as it closes, so the
            // picture is removed after that.
            sessions.closeSessions(for: id)
            credentials.deleteAll(for: id)
            previews.remove(for: id)
        }
        sharedFolders.removeAll(for: ids)
        library.delete(ids)
    }

    /// Erases the library, trusted hosts, previews and preferences.
    ///
    /// - Parameter everywhere: Also remove the computers from the user's
    ///   other devices, along with every saved password and SSH key. When
    ///   false, iCloud sync is turned off here first and stays off, so what
    ///   is in iCloud is neither changed nor brought back — and the keychain
    ///   is left alone, because iCloud Keychain would carry a removal to the
    ///   other devices too.
    public func eraseAllContent(everywhere: Bool) {
        sessions.closeAll()
        if everywhere {
            library.eraseAll()
            credentials.eraseEverything()
        } else {
            sync.isEnabled = false
            library.eraseThisDeviceOnly()
        }
        // This also starts the list afresh when it could not be read.
        try? knownHosts.removeAll()
        try? trustedServers.removeAll()
        previews.removeAll()
        sharedFolders.removeAll()
        settings.reset()
        if !everywhere {
            settings.syncsWithICloud = false
        }
    }
}

/// Stand-ins for what discovery finds.
public struct SampleDiscovery: Sendable {
    public var nearby: [NearbyComputer]
    public var tailscale: [TailscaleDevice]

    public init(nearby: [NearbyComputer] = [], tailscale: [TailscaleDevice] = []) {
        self.nearby = nearby
        self.tailscale = tailscale
    }
}

/// Every open session.
@Observable
public final class SessionManager {
    public private(set) var sessions: [RemoteSession] = []

    @ObservationIgnored private let library: LibraryStore
    @ObservationIgnored private let credentials: CredentialStore
    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let sshKeys: SSHKeyStore
    @ObservationIgnored private let knownHosts: KnownHostsStore
    @ObservationIgnored private let trustedServers: KnownHostsStore
    @ObservationIgnored private let previews: PreviewStore
    @ObservationIgnored private let sharedFolders: SharedFolderStore
    /// Asked whether a session counts as a use of the app, with how long
    /// ago it connected: when it is closed while it is connected, and when
    /// the app is left with it open.
    @ObservationIgnored var sessionCountsAsUse: ((TimeInterval) -> Bool)?

    init(
        library: LibraryStore,
        credentials: CredentialStore,
        settings: AppSettings,
        sshKeys: SSHKeyStore,
        knownHosts: KnownHostsStore,
        trustedServers: KnownHostsStore,
        previews: PreviewStore,
        sharedFolders: SharedFolderStore
    ) {
        self.library = library
        self.credentials = credentials
        self.settings = settings
        self.sshKeys = sshKeys
        self.knownHosts = knownHosts
        self.trustedServers = trustedServers
        self.previews = previews
        self.sharedFolders = sharedFolders
    }

    public func session(_ id: RemoteSession.ID?) -> RemoteSession? {
        guard let id else { return nil }
        return sessions.first { $0.id == id }
    }

    /// The live session for a computer, if one is open.
    public func session(for computerID: Computer.ID) -> RemoteSession? {
        sessions.first { $0.computer.id == computerID && $0.phase != .ended }
    }

    /// Opens a session to a saved computer, reusing one that is already open.
    /// One that has failed tries again.
    ///
    /// - Parameter configure: Adjusts the settings for this session only, for
    ///   "connect using…" actions. The computer's saved settings are untouched.
    @discardableResult
    public func open(
        _ computer: Computer,
        configure: ((inout ConnectionSettings) -> Void)? = nil
    ) -> RemoteSession {
        if let existing = session(for: computer.id) {
            if let configure {
                existing.update(keepsChange: false, configure)
            }
            if case .failed = existing.phase {
                existing.retry()
            }
            return existing
        }
        let current = library.computer(computer.id)
        var resolved = current ?? computer
        configure?(&resolved.settings)
        let session = RemoteSession(
            computer: resolved,
            isSaved: current != nil,
            persistsSettings: configure == nil,
            library: library,
            credentials: credentials,
            settings: settings,
            sshKeys: sshKeys,
            knownHosts: knownHosts,
            trustedServers: trustedServers,
            previews: previews,
            sharedFolders: sharedFolders)
        follow(session)
        sessions.append(session)
        return session
    }

    /// Opens a session on the computer that is in the app itself.
    @discardableResult
    public func openDemo() -> RemoteSession {
        open(DemoComputer.make())
    }

    private func follow(_ session: RemoteSession) {
        // Trying the demo is not using the app yet.
        guard !session.isDemo else { return }
        session.countsAsUse = { [weak self] duration in
            self?.sessionCountsAsUse?(duration) ?? false
        }
    }

    /// Has every open session count as a use of the app, if it has not: the
    /// app is being left or quit with them open.
    func noteUse() {
        for session in sessions {
            session.noteUse()
        }
    }

    /// Opens a session to an address that is not in the library.
    @discardableResult
    public func open(_ target: ConnectionTarget) -> RemoteSession {
        if let saved = library.existingComputer(host: target.host, port: target.port) {
            return open(saved)
        }
        var computer = Computer(
            name: target.name ?? "",
            host: target.host,
            port: target.port,
            username: target.username,
            kind: target.kind,
            remoteProtocol: target.remoteProtocol,
            settings: settings.defaultConnection)
        if !target.kind.isApple {
            computer.settings = ConnectionSettings.defaults(for: target.kind)
        }
        computer.origin = target.origin
        computer.ssh.isEnabled = target.usesSSH
        if target.observeOnly {
            computer.settings.observeOnly = true
        }
        let session = RemoteSession(
            computer: computer,
            isSaved: false,
            initialPassword: target.password,
            library: library,
            credentials: credentials,
            settings: settings,
            sshKeys: sshKeys,
            knownHosts: knownHosts,
            trustedServers: trustedServers,
            previews: previews,
            sharedFolders: sharedFolders)
        follow(session)
        sessions.append(session)
        return session
    }

    /// - Returns: What its computer is still to be told, as
    ///   ``RemoteSession/end()`` does.
    @discardableResult
    public func close(_ session: RemoteSession) -> Task<Void, Never>? {
        let last = session.end()
        if !session.isSaved {
            credentials.deleteAll(for: session.computer.id)
        }
        sessions.removeAll { $0.id == session.id }
        return last
    }

    public func closeSessions(for computerID: Computer.ID) {
        for session in sessions where session.computer.id == computerID {
            close(session)
        }
    }

    /// - Returns: What their computers are still to be told. Empty when the
    ///   app can quit at once.
    @discardableResult
    public func closeAll() -> [Task<Void, Never>] {
        sessions.compactMap { close($0) }
    }
}
