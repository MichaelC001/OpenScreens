import Foundation

/// How far a connection has got, for the connecting overlay.
public enum RDPPhase: Equatable, Sendable {
    /// Asking the server which security it takes.
    case negotiating
    /// Setting up TLS.
    case securing
    /// Proving the account to the server.
    case authenticating
    /// Describing client and server to each other, and starting the session.
    case startingSession
}

/// What happens in a session, as it happens.
public enum RDPEvent: Sendable {
    case phase(RDPPhase)
    /// The session is up, with a desktop of this size. Comes again, with the
    /// new size, whenever the server resizes the desktop.
    case desktop(width: Int, height: Int)
    /// Part of the picture changed; ``RDPClient/takeUpdates()`` has it.
    case picture
    case pointer(RDPPointerUpdate)
    case clipboardText(String)
    case bell
    /// A folder that was to be shared is not.
    case folderNotShared(RDPFolder, RDPFolderProblem)
    /// The connection ended: for the reason given, or with none when the
    /// client ended it.
    case ended(RDPError?)
}

/// Why a folder could not be shared.
public enum RDPFolderProblem: Equatable, Sendable {
    /// It is gone, or may not be read by this app.
    case cannotBeOpened
    /// The server does not take it. An administrator can have it take none.
    case refused
}

public enum RDPPointerUpdate: Equatable, Sendable {
    case shape(RDPPointer, cacheIndex: Int)
    case cached(index: Int)
    case hidden
    case systemDefault
}

/// What the server presented its TLS connection with, for the user to vouch
/// for when nobody they trust has signed it.
public struct RDPServerCertificate: Sendable {
    /// The chain, the server's own certificate first, in DER.
    public var chain: [Data]
    public var host: String
}
