import Foundation

/// What a connection asks the server for, and signs in with.
public struct RDPConfiguration: Sendable, Equatable {

    /// The name the server is reached by, for TLS and for the name the
    /// sign-in is meant for (`TERMSRV/host`).
    public var host: String

    /// As typed: `name`, `DOMAIN\name` or `name@domain`.
    public var username: String
    public var password: String

    /// What this device calls itself to the server, which Windows shows in
    /// its list of sessions. Fifteen characters at most.
    public var clientName: String

    /// The desktop to ask for, in pixels.
    public var desktopWidth: Int
    public var desktopHeight: Int
    /// How much larger than at 100% Windows draws things, in percent: 200
    /// for a desktop with twice as many pixels to each point.
    public var desktopScaleFactor: Int
    /// 100, 140 or 180, which is what the field takes.
    public var deviceScaleFactor: Int

    /// The Windows keyboard layout to start the session in (a KLID such as
    /// 0x0409 for US English), so keys typed by position mean the same as
    /// they do here.
    public var keyboardLayout: UInt32

    /// Share text between the clipboards.
    public var clipboard: Bool

    /// Let the desktop follow the size of the window, where the server can.
    public var resizesDesktop: Bool

    /// Without a player here, have the sound come out of the server's own
    /// loudspeakers. Otherwise there is none.
    public var playsSoundThere = false

    /// How much of Windows' look the session keeps.
    public var experience: RDPExperience

    public init(
        host: String,
        username: String,
        password: String,
        clientName: String = "OpenScreens",
        desktopWidth: Int = 1920,
        desktopHeight: Int = 1080,
        desktopScaleFactor: Int = 100,
        deviceScaleFactor: Int = 100,
        keyboardLayout: UInt32 = 0x0409,
        clipboard: Bool = true,
        resizesDesktop: Bool = true,
        experience: RDPExperience = RDPExperience()
    ) {
        self.host = host
        self.username = username
        self.password = password
        self.clientName = clientName
        self.desktopWidth = desktopWidth
        self.desktopHeight = desktopHeight
        self.desktopScaleFactor = desktopScaleFactor
        self.deviceScaleFactor = deviceScaleFactor
        self.keyboardLayout = keyboardLayout
        self.clipboard = clipboard
        self.resizesDesktop = resizesDesktop
        self.experience = experience
    }

    /// The account and the domain it belongs to. `DOMAIN\name` names the
    /// domain; a name with an `@` is a user principal name and goes to the
    /// server whole, with no domain; a plain name has none either, and the
    /// server looks for it on its own.
    public var account: (domain: String, user: String) {
        let trimmed = username.trimmingCharacters(in: .whitespaces)
        if let slash = trimmed.firstIndex(of: "\\") {
            return (String(trimmed[..<slash]), String(trimmed[trimmed.index(after: slash)...]))
        }
        return ("", trimmed)
    }

    /// A desktop size the protocol takes: even, from 200 to 8192 pixels.
    public static func usableSize(width: Int, height: Int) -> (width: Int, height: Int) {
        func clamp(_ value: Int) -> Int { min(8192, max(200, value)) & ~1 }
        return (clamp(width), clamp(height))
    }

    /// The device scale factor the field takes that is nearest to a scale.
    public static func deviceScaleFactor(forPercent percent: Int) -> Int {
        [100, 140, 180].min { abs($0 - percent) < abs($1 - percent) } ?? 100
    }
}

/// How much of Windows' look a session keeps: Microsoft's client calls these
/// the experience. Each one left out is less to draw and to send, and leaves
/// the desktop plainer than it is at the computer. Windows takes them when a
/// session is signed in to or reconnected to.
public struct RDPExperience: Sendable, Hashable {
    /// The picture behind the desktop's icons, or a plain colour.
    public var wallpaper: Bool
    /// A window being moved or resized shows what is in it, or an outline.
    public var windowContentsWhileDragging: Bool
    /// Menus, tooltips and windows move and fade as they open and close.
    public var animations: Bool
    /// Windows, buttons and the taskbar are drawn in the theme, or plainly.
    public var visualStyles: Bool
    /// Text is smoothed, with ClearType where Windows uses it.
    public var fontSmoothing: Bool
    /// Desktop composition: transparency and the effects drawn with it.
    public var desktopComposition: Bool

    /// Everything, as at the computer.
    public init(
        wallpaper: Bool = true,
        windowContentsWhileDragging: Bool = true,
        animations: Bool = true,
        visualStyles: Bool = true,
        fontSmoothing: Bool = true,
        desktopComposition: Bool = true
    ) {
        self.wallpaper = wallpaper
        self.windowContentsWhileDragging = windowContentsWhileDragging
        self.animations = animations
        self.visualStyles = visualStyles
        self.fontSmoothing = fontSmoothing
        self.desktopComposition = desktopComposition
    }

    /// The performance flags of TS_EXTENDED_INFO_PACKET: some take a thing
    /// away, some put one in.
    public var performanceFlags: UInt32 {
        var flags: UInt32 = 0
        if !wallpaper { flags |= 0x0000_0001 }                      // PERF_DISABLE_WALLPAPER
        if !windowContentsWhileDragging { flags |= 0x0000_0002 }    // PERF_DISABLE_FULLWINDOWDRAG
        if !animations { flags |= 0x0000_0004 }                     // PERF_DISABLE_MENUANIMATIONS
        if !visualStyles { flags |= 0x0000_0008 }                   // PERF_DISABLE_THEMING
        if fontSmoothing { flags |= 0x0000_0080 }                   // PERF_ENABLE_FONT_SMOOTHING
        if desktopComposition { flags |= 0x0000_0100 }              // PERF_ENABLE_DESKTOP_COMPOSITION
        return flags
    }
}
