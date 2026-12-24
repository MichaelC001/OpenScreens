import Foundation

/// What of this device a session may use.
public struct RDPDevices: Sendable {
    /// Where the sound of the session is played. With none, the server is
    /// asked to send none.
    public var player: (any RDPSoundPlayer)?
    /// What the programs there may record. With none, they find no microphone.
    public var microphone: (any RDPMicrophone)?
    /// Folders here that show there as drives.
    public var folders: [RDPFolder]

    public init(
        player: (any RDPSoundPlayer)? = nil, microphone: (any RDPMicrophone)? = nil, folders: [RDPFolder] = []
    ) {
        self.player = player
        self.microphone = microphone
        self.folders = folders
    }
}

/// A folder here that the server may use. It gets at what is in the folder,
/// and at nothing else: `..` does not lead out of it, and neither does a
/// symbolic link.
public struct RDPFolder: Sendable, Hashable {
    /// What the drive is called, next to the name of this device.
    public var name: String
    public var path: String
    /// Whether the server may only read what is in it.
    public var isReadOnly: Bool

    public init(name: String, path: String, isReadOnly: Bool = false) {
        self.name = name
        self.path = path
        self.isReadOnly = isReadOnly
    }
}
